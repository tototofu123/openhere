; OpenHere — grid module
; Part of the v1.0.0 module split. See src/OpenHere.ahk.

; ------------------------------------------------------------
; The slot ladder.
;
; Every monitor is tiled with a grid whose boundaries are FRACTIONS of
; that monitor's work area — nothing is hard-coded in pixels. Which
; ladder the monitor uses depends on its shape:
;
;   horizontal screen: two halves (left, right) -> 2x2 -> 2x3 -> 3x3
;                      slots: 2, 4, 6, 9
;   vertical screen:   three thirds (top, middle, bottom) -> 2x3 -> 3x3
;                      slots: 3, 6, 9
;
; With nothing on a monitor the first rung is used: halves filled left
; to right on a horizontal screen, thirds filled top to bottom on a
; vertical one. Later windows fill free slots of the rung that fits what
; is already there; when that rung is full the crowded splitter deepens
; it (split the left window on a horizontal screen, the top one on a
; vertical screen, subject to the browser rule).
;
; Fill order follows the monitor's aspect ratio:
;   horizontal / landscape -> column-major: TL, BL, TR, BR
;   vertical / portrait    -> row-major:    TL, TR, BL, BR
; ------------------------------------------------------------
LadderRungs(wa) {
    if (wa.bottom - wa.top > wa.right - wa.left)
        return [
            {cols: [0, 1],           rows: [0, 1/3, 2/3, 1]},
            {cols: [0, 0.5, 1],      rows: [0, 1/3, 2/3, 1]},
            {cols: [0, 1/3, 2/3, 1], rows: [0, 1/3, 2/3, 1]}]
    return [
        {cols: [0, 0.5, 1], rows: [0, 1]},
        {cols: [0, 0.5, 1], rows: [0, 0.5, 1]},
        {cols: [0, 0.5, 1], rows: [0, 1/3, 2/3, 1]},
        {cols: [0, 1/3, 2/3, 1], rows: [0, 1/3, 2/3, 1]}]
}


GridSlots(grid) {
    return (grid.cols.Length - 1) * (grid.rows.Length - 1)
}


DefaultGrid(wa) {
    ; first rung: horizontal -> two halves left to right, vertical -> thirds
    return LadderRungs(wa)[1]
}


; A window belongs to a grid when all four edges sit on grid boundaries.
; It may span several cells — a full-width PDF is a perfect fit for a
; 2x3 or 3x3 grid and should not collapse that grid back to one column.
WindowFitsGrid(w, cells) {
    for x in [w.l, w.r] {
        found := false
        for cell in cells {
            if (Abs(x - cell.l) <= 7 || Abs(x - cell.r) <= 7) {
                found := true
                break
            }
        }
        if !found
            return false
    }
    for y in [w.t, w.b] {
        found := false
        for cell in cells {
            if (Abs(y - cell.t) <= 7 || Abs(y - cell.b) <= 7) {
                found := true
                break
            }
        }
        if !found
            return false
    }
    return true
}


; The rung that best explains the windows already on screen. More aligned
; windows win; a coarser rung wins ties; a rung with room wins last.
RungScore(rung, wa, occ) {
    cells := GridCells(rung, wa)
    aligned := 0
    for w in occ
        if WindowFitsGrid(w, cells)
            aligned++
    free := 0
    for cell in cells
        if !CellOccupied(cell, occ)
            free++
    return aligned * 1000 - GridSlots(rung) * 100 + free
}


DetectGrid(occ, wa) {
    waW := wa.right - wa.left, waH := wa.bottom - wa.top
    if (waW <= 0 || waH <= 0)
        return ""
    if (occ.Length = 0)
        return DefaultGrid(wa)
    rungs := LadderRungs(wa)
    best := rungs[1], bestScore := -99999
    for rung in rungs {
        score := RungScore(rung, wa, occ)
        if (score > bestScore) {
            bestScore := score
            best := rung
        }
    }
    return best
}


GridCells(grid, wa) {
    ; landscape fills down each column first (TL, BL, TR, BR);
    ; portrait fills across each row first (TL, TR, BL, BR).
    ; ci/ri are the column/row index of the cell — the free-space code
    ; needs them to find out which cells touch each other.
    waW := wa.right - wa.left, waH := wa.bottom - wa.top
    landscape := (waW >= waH)
    cols := grid.cols, rows := grid.rows
    nCol := cols.Length - 1, nRow := rows.Length - 1
    cells := []
    addCell(c, r) => cells.Push({l: wa.left + Round(cols[c] * waW),
                                 t: wa.top  + Round(rows[r] * waH),
                                 r: wa.left + Round(cols[c + 1] * waW),
                                 b: wa.top  + Round(rows[r + 1] * waH),
                                 ci: c, ri: r})
    if (landscape) {
        Loop nCol {
            c := A_Index
            Loop nRow
                addCell(c, A_Index)
        }
    } else {
        Loop nRow {
            r := A_Index
            Loop nCol
                addCell(A_Index, r)
        }
    }
    return cells
}


GridName(grid) {
    return IsObject(grid) ? (grid.cols.Length - 1) "x" (grid.rows.Length - 1) : "none"
}


; ------------------------------------------------------------
; Free space is a region, not a cell.
;
; The ladder fills a monitor one cell at a time, but what is left
; over is not a cell: it is the empty part of the monitor. When the
; bottom row of a 2x3 grid is empty, that row is one 1/3 slot, not
; two 1/6 cells — and a window that lands there should fill the
; whole row instead of one half of it.
;
; Touching free cells may merge into one region, but only when the
; merged rectangle is exactly a slot of some rung of the ladder: the
; bottom row of a portrait 2x3 is the bottom third of the 1x3 rung, so
; it merges. The right column of a portrait 2x3 is no rung's slot (the
; portrait ladder has no vertical bands), so it does NOT merge — the
; next window takes the top-right cell, not the whole right side.
; The first rung of the ladder is left alone entirely: it is the base
; layout (halves on a landscape screen, thirds on a portrait one) and
; its cells are filled one at a time.
; ------------------------------------------------------------
GridAllowsMerge(grid, wa) {
    if !IsObject(grid)
        return false
    first := LadderRungs(wa)[1]
    ; the rungs all have a different shape, so the sizes are enough
    return !(grid.cols.Length = first.cols.Length
             && grid.rows.Length = first.rows.Length)
}


; Is this rectangle exactly one slot of any rung of this monitor's
; ladder? wa is the work-area rect the cells were computed from.
RectIsRungSlot(l, t, r, b, wa) {
    for rung in LadderRungs(wa) {
        for c in GridCells(rung, wa) {
            if (Abs(c.l - l) <= 2 && Abs(c.t - t) <= 2
                && Abs(c.r - r) <= 2 && Abs(c.b - b) <= 2)
                return true
        }
    }
    return false
}


; The empty parts of the grid, in fill order. Each region is a
; rectangle: {l, t, r, b, cells}.
FreeRegions(cells, occ, allowMerge := true) {
    byKey := Map()
    free := Map()
    waL := waT := 0, waR := waB := 0
    firstCell := true
    for cell in cells {
        key := cell.ci "," cell.ri
        byKey[key] := cell
        if !CellOccupied(cell, occ)
            free[key] := true
        if firstCell {
            waL := cell.l, waT := cell.t, waR := cell.r, waB := cell.b
            firstCell := false
        } else {
            waL := Min(waL, cell.l), waT := Min(waT, cell.t)
            waR := Max(waR, cell.r), waB := Max(waB, cell.b)
        }
    }
    wa := {left: waL, top: waT, right: waR, bottom: waB}
    regions := []
    taken := Map()
    for cell in cells {
        key := cell.ci "," cell.ri
        if !free.Has(key) || taken.Has(key)
            continue
        c0 := cell.ci, c1 := cell.ci, r0 := cell.ri, r1 := cell.ri
        if allowMerge {
            ; Grow the rectangle as long as every cell it would add is
            ; free and not already claimed by an earlier region. Checking
            ; only the corners is not enough: a 3-wide rectangle growing
            ; downward must test its middle cell too, or it would swallow
            ; an occupied centre cell and place the newcomer on top of
            ; the window that already owns it.
            changed := true
            while changed {
                changed := false
                loop {
                    ok := true
                    ri := r0
                    while (ri <= r1) {
                        k := (c1 + 1) "," ri
                        if (!free.Has(k) || taken.Has(k)) {
                            ok := false
                            break
                        }
                        ri += 1
                    }
                    if !ok
                        break
                    c1 += 1
                    changed := true
                }
                loop {
                    ok := true
                    ri := r0
                    while (ri <= r1) {
                        k := (c0 - 1) "," ri
                        if (!free.Has(k) || taken.Has(k)) {
                            ok := false
                            break
                        }
                        ri += 1
                    }
                    if !ok
                        break
                    c0 -= 1
                    changed := true
                }
                loop {
                    ok := true
                    ci := c0
                    while (ci <= c1) {
                        k := ci "," (r1 + 1)
                        if (!free.Has(k) || taken.Has(k)) {
                            ok := false
                            break
                        }
                        ci += 1
                    }
                    if !ok
                        break
                    r1 += 1
                    changed := true
                }
                loop {
                    ok := true
                    ci := c0
                    while (ci <= c1) {
                        k := ci "," (r0 - 1)
                        if (!free.Has(k) || taken.Has(k)) {
                            ok := false
                            break
                        }
                        ci += 1
                    }
                    if !ok
                        break
                    r0 -= 1
                    changed := true
                }
            }
            ; The grown rectangle is only handed out whole when it is a
            ; real slot of the ladder (see the header comment). Anything
            ; else — a full-height column on a portrait screen, the whole
            ; monitor, an L-corner sum — falls back to the seed cell,
            ; which is the next slot in fill order.
            if (c1 > c0 || r1 > r0) {
                gTl := byKey[c0 "," r0]
                gBr := byKey[c1 "," r1]
                if !RectIsRungSlot(gTl.l, gTl.t, gBr.r, gBr.b, wa) {
                    c0 := cell.ci, c1 := cell.ci
                    r0 := cell.ri, r1 := cell.ri
                }
            }
        }
        ci := c0
        while ci <= c1 {
            ri := r0
            while ri <= r1 {
                taken[ci "," ri] := true
                ri += 1
            }
            ci += 1
        }
        tl := byKey[c0 "," r0]
        br := byKey[c1 "," r1]
        regions.Push({l: tl.l, t: tl.t, r: br.r, b: br.b,
                      cells: (c1 - c0 + 1) * (r1 - r0 + 1)})
    }
    return regions
}


CollectOccupied(targetMon, excludeHwnd, wa) {
    occ := []
    waW := wa.right - wa.left
    waH := wa.bottom - wa.top
    for hwnd in WinGetList() {
        if (hwnd = excludeHwnd)
            continue
        if !DllCall("IsWindowVisible", "ptr", hwnd, "int")
            continue
        if (WinGetMinMax(hwnd) = -1)               ; minimized
            continue
        exStyle := DllCall("GetWindowLongPtrW", "ptr", hwnd, "int", GWL_EXSTYLE, "ptr")
        if (exStyle & WS_EX_TOOLWINDOW)
            continue
        cloaked := 0
        DllCall("dwmapi\DwmGetWindowAttribute", "ptr", hwnd, "uint", DWMWA_CLOAKED,
                "uint*", &cloaked, "uint", 4, "int")
        if (cloaked != 0)
            continue
        cls := WinGetClass(hwnd)
        if (SubStr(cls, 1, 13) = "Microsoft.UI." || SubStr(cls, 1, 11) = "Windows.UI.")
            continue
        shell := false
        for ignore in SHELL_CLASSES
            if (StrCompare(cls, ignore, false) = 0) {
                shell := true
                break
            }
        if shell
            continue
        ; No home-monitor equality check: a window straddling two
        ; monitors covers cells on THIS one too. Inclusion is decided
        ; by the clipped overlap below (slivers under 40px or under 8%
        ; of the work area are skipped there).
        rc := VisibleRect(hwnd)
        l := Max(rc.left, wa.left), t := Max(rc.top, wa.top)
        r := Min(rc.right, wa.right), b := Min(rc.bottom, wa.bottom)
        if (r - l < 40 || b - t < 40)
            continue
        if ((r - l) * (b - t) < 0.08 * waW * waH)  ; tiny widgets don't dictate layout
            continue
        proc := StrLower(WinGetProcessName(hwnd))
        ; A small floating widget (chat bubble, media popup) overlaps a
        ; cell without owning it. It must not hide the remaining space
        ; from the next window that is looking for a free slot.
        solid := (r - l) * (b - t) >= 0.10 * waW * waH
        occ.Push({hwnd: hwnd, l: l, t: t, r: r, b: b, proc: proc,
                  solid: solid,
                  isBrowser: IsBrowserProc(proc),
                  lastActive: gLastActive.Has(hwnd) ? gLastActive[hwnd] : 0})
    }
    return occ
}


CellOccupied(cell, occ) {
    cellArea := (cell.r - cell.l) * (cell.b - cell.t)
    if (cellArea <= 0)
        return false
    for w in occ {
        ol := Max(w.l, cell.l), ot := Max(w.t, cell.t)
        orr := Min(w.r, cell.r), ob := Min(w.b, cell.b)
        if (orr > ol && ob > ot) {
            cover := (orr - ol) * (ob - ot) / cellArea
            ; A "solid" window owns a cell at 40% cover. A small floating
            ; widget is ignored for grid purposes, but if it fills most
            ; of one cell (0.75+) the cell is still not free — otherwise
            ; the newcomer lands exactly on top of it. Solidity is
            ; relative to the monitor, so on a 3x3 rung a 9% window can
            ; be non-solid yet own its whole cell.
            threshold := (w.HasOwnProp("solid") && !w.solid) ? 0.75 : 0.4
            if (cover >= threshold)
                return true
        }
    }
    return false
}


RectsOverlap(a, b, margin := 8) {
    return (a.l < b.r + margin && a.r > b.l - margin
         && a.t < b.b + margin && a.b > b.t - margin)
}


; Window to split when a monitor is full. The ladder grows from the left
; on a horizontal screen and from the top on a vertical one, so that is
; the window we split first. Browsers are only split by browsers; other
; apps never take a browser's space — that rule always wins over position.
FindSplitTarget(occ, isBrowser, wa) {
    global gSplitAt, gUserShape
    minArea := 0.08 * (wa.right - wa.left) * (wa.bottom - wa.top)
    waArea := (wa.right - wa.left) * (wa.bottom - wa.top)
    landscape := (wa.right - wa.left >= wa.bottom - wa.top)
    eligible(w) {
        if (!isBrowser && w.isBrowser)              ; other apps never split a browser
            return false
        if (w.hwnd = WinExist("A"))
            return false
        ; A window the user sized by hand is theirs: splitting it back
        ; is the "keeps readjusting my window" complaint.
        if (gUserShape.Has(w.hwnd))
            return false
        if (gSplitAt.Has(w.hwnd) && A_TickCount - gSplitAt[w.hwnd] < 30000)
            return false
        ; A maximized or fullscreen window cannot be shrunk to half a
        ; cell: SetWindowPos on it is ignored and the newcomer would be
        ; squeezed into a strip under the maximized window.
        if ((w.r - w.l) * (w.b - w.t) >= 0.95 * waArea)
            return false
        if (DllCall("IsWindow", "ptr", w.hwnd, "int") && WinGetMinMax(w.hwnd) = 1)
            return false
        return (w.r - w.l) * (w.b - w.t) >= minArea
    }
    better(a, b) {
        if (!b)
            return true
        ; prefer the left / top-most slot, then the least recently used
        pa := landscape ? a.l : a.t
        pb := landscape ? b.l : b.t
        if (Abs(pa - pb) > 24)
            return pa < pb
        return a.lastActive < b.lastActive
    }
    best := 0
    for w in occ {
        if !eligible(w)
            continue
        if better(w, best)
            best := w
    }
    if (isBrowser && best && !best.isBrowser) {
        ; Prefer a browser as the split partner, but accept a non-browser
        ; if there is no browser on this monitor. Pick the browser by the
        ; same left/top-then-least-recently-used rule, not by list order.
        bestBrowser := 0
        for w in occ {
            if (w.isBrowser && eligible(w) && better(w, bestBrowser))
                bestBrowser := w
        }
        if (bestBrowser)
            return bestBrowser
    }
    return best
}


; Area of the union of axis-aligned rectangles {l,t,r,b}. Summing the
; per-rectangle intersections instead double-counts wherever obstacles
; overlap each other, which distorts the least-overlap choice in
; FindSmallSpot (a spot under two overlapping windows looked worse than
; a spot under one larger window with more real cover). Slab method:
; between consecutive distinct x-edges the set of covering rectangles is
; constant, so the covered height there is a 1-D interval union.
RectsUnionArea(rects) {
    if (rects.Length = 0)
        return 0
    xs := []
    for r in rects {
        for x in [r.l, r.r] {
            seen := false
            for ux in xs
                if (ux = x) {
                    seen := true
                    break
                }
            if !seen
                xs.Push(x)
        }
    }
    ; insertion sort, n is tiny (<= 2 per rectangle)
    Loop xs.Length {
        i := A_Index
        while (i > 1 && xs[i - 1] > xs[i]) {
            tmp := xs[i - 1]
            xs[i - 1] := xs[i]
            xs[i] := tmp
            i -= 1
        }
    }
    area := 0
    Loop (xs.Length - 1) {
        x0 := xs[A_Index], x1 := xs[A_Index + 1]
        if (x1 <= x0)
            continue
        ivals := []
        for r in rects {
            if (r.l <= x0 && r.r >= x1 && r.b > r.t)
                ivals.Push({t: r.t, b: r.b})
        }
        if (ivals.Length = 0)
            continue
        ; sort intervals by top the same way, then merge
        Loop ivals.Length {
            i := A_Index
            while (i > 1 && ivals[i - 1].t > ivals[i].t) {
                tmp := ivals[i - 1]
                ivals[i - 1] := ivals[i]
                ivals[i] := tmp
                i -= 1
            }
        }
        coveredH := 0
        curT := ivals[1].t, curB := ivals[1].b
        for i, iv in ivals {
            if (i = 1)
                continue
            if (iv.t <= curB) {
                if (iv.b > curB)
                    curB := iv.b
            } else {
                coveredH += curB - curT
                curT := iv.t, curB := iv.b
            }
        }
        coveredH += curB - curT
        area += (x1 - x0) * coveredH
    }
    return area
}


; A small, readable window: about 1/8 of the monitor's area. Try that size
; first, then 1/4, in the first gap that avoids every existing window and its
; title-bar buttons. If nothing fits, pick the position with the least overlap.
FindSmallSpot(wa, obstacles) {
    landscape := (wa.right - wa.left >= wa.bottom - wa.top)
    for div in [3, 4] {
        ww := Min(wa.right - wa.left, Max(320, (wa.right - wa.left) // div))
        wh := Min(wa.bottom - wa.top, Max(240, (wa.bottom - wa.top) // div))
        spanX := Max(0, wa.right - wa.left - ww)
        spanY := Max(0, wa.bottom - wa.top - wh)
        best := 0, bestCover := 0
        Loop 13 {
            ix := A_Index - 1
            Loop 13 {
                iy := A_Index - 1
                c := landscape ? ix : iy
                r := landscape ? iy : ix
                x := wa.left + Round(c * spanX / 12)
                y := wa.top + Round(r * spanY / 12)
                cand := {l: x, t: y, r: x + ww, b: y + wh}
                ; Real covered area (union), not the sum of overlaps:
                ; overlapping obstacles must not count the same pixels twice.
                hits := []
                for w in obstacles {
                    ol := Max(x, w.l), ot := Max(y, w.t)
                    orr := Min(x + ww, w.r), ob := Min(y + wh, w.b)
                    if (orr > ol && ob > ot)
                        hits.Push({l: ol, t: ot, r: orr, b: ob})
                }
                cover := RectsUnionArea(hits)
                if (cover = 0)
                    return cand
                if (!best || cover < bestCover) {
                    best := cand
                    bestCover := cover
                }
            }
        }
        if (div = 3) {
            bestThird := best
            thirdCover := bestCover
        }
    }
    return (bestThird && thirdCover <= bestCover) ? bestThird : best
}


; May the tidy move this window at all?
; onlyPlaced = true tidies just the windows OpenHere placed itself. The
; automatic tidy uses it: a window the user arranged by hand is theirs,
; and yanking it back is the "readjusting" the user complains about.
; The window the user is working in is never touched.
TidyMayMove(hwnd, onlyPlaced) {
    global gPlaced, gUserShape
    if (onlyPlaced && !gPlaced.Has(hwnd))
        return false
    ; A window the user resized by hand keeps their size: tidying it back
    ; into its slot is the "keeps readjusting" complaint.
    if (gUserShape.Has(hwnd))
        return false
    if (hwnd = WinExist("A"))
        return false
    ; An app that arranges its own window (Task Manager) must not be
    ; flushed back into a slot: it would resize itself again and the
    ; two would fight over the size.
    if (DllCall("IsWindow", "ptr", hwnd, "int")
        && IsSelfManagingProc(WinGetProcessName(hwnd)))
        return false
    ; A maximized window is where the user put it. Flushing it back into a
    ; cell is the "it keeps going back to half screen" complaint.
    if (DllCall("IsWindow", "ptr", hwnd, "int") && WinGetMinMax(hwnd) = 1)
        return false
    ; The user is holding the mouse button: they are moving or resizing
    ; something. Do not move windows under their hand.
    if GetKeyState("LButton", "P")
        return false
    return true
}


; ------------------------------------------------------------
; Snap-tidy: windows already living in the grid get flushed exactly to
; the slot edges. Apps drift after birth (session restore, self-centering);
; this is what makes it LOOK snapped.
;
; A window can cover several slots — a full-width PDF owns a whole row of
; a 2x3 grid. Union the cells it covers before comparing sizes, otherwise
; those spanning windows are never tidied and stay a few pixels off the
; monitor edge. Only near-members are touched: center inside the union,
; size within 30%, so unrelated floating windows are left alone.
; ------------------------------------------------------------
TidyGrid(targetMon, onlyPlaced := false) {
    global gPlaced
    wa := MonitorWorkArea(targetMon)
    occ := CollectOccupied(targetMon, 0, wa)
    grid := DetectGrid(occ, wa)
    if (grid = "")
        return
    cells := GridCells(grid, wa)
    for w in occ {
        if !TidyMayMove(w.hwnd, onlyPlaced)
            continue
        l := 0, t := 0, r := 0, b := 0, n := 0
        for cell in cells {
            ol := Max(w.l, cell.l), ot := Max(w.t, cell.t)
            orr := Min(w.r, cell.r), ob := Min(w.b, cell.b)
            if (orr <= ol || ob <= ot)
                continue
            cover := (orr - ol) * (ob - ot) / ((cell.r - cell.l) * (cell.b - cell.t))
            if (cover < 0.5)
                continue
            if (!n || cell.l < l)
                l := cell.l
            if (!n || cell.t < t)
                t := cell.t
            if (!n || cell.r > r)
                r := cell.r
            if (!n || cell.b > b)
                b := cell.b
            n++
        }
        if !n
            continue
        cx := (w.l + w.r) / 2, cy := (w.t + w.b) / 2
        if (cx < l || cx > r || cy < t || cy > b)
            continue
        slotW := r - l, slotH := b - t
        if (Abs((w.r - w.l) - slotW) > slotW * 0.3
            || Abs((w.b - w.t) - slotH) > slotH * 0.3)
            continue
        if (Abs(w.l - l) <= 3 && Abs(w.t - t) <= 3
            && Abs(w.r - r) <= 3 && Abs(w.b - b) <= 3)
            continue
        SetWindowPosRect(w.hwnd, l, t, slotW, slotH)
        Log("tidied " w.hwnd " flush into " GridName(grid) " slots")
    }
}


; ------------------------------------------------------------
; Split partners with a minimum size
;
; Chrome-style apps and terminals refuse to shrink below their own
; minimum width/height. If one side of a split ends up wider than the
; slot we gave it, it would overlap its neighbour. Move the shared edge
; to that side's real edge instead, shrinking the partner. The window
; with the constraint keeps its size; the other one gives up the space.
; ------------------------------------------------------------
; Is a split result too small to hand a newcomer? A partner with a huge
; minimum size can squeeze the other side to the 320px floor in
; ResolveSplitSizes — a full-height sliver at the screen edge that then
; gets remembered as the window's restore slot. Automatic placement
; falls back to FindSmallSpot instead of shipping that.
SplitSpotTooSmall(spot, wa) {
    w := spot.r - spot.l, h := spot.b - spot.t
    return (w <= 320 || w < (wa.right - wa.left) // 6
        || h <= 240 || h < (wa.bottom - wa.top) // 6)
}


ResolveSplitSizes(a, b, actualA, actualB) {
    static MIN_W := 320, MIN_H := 240
    horizontal := (Abs(a.r - b.l) <= 8 || Abs(b.r - a.l) <= 8)
    if horizontal {
        leftFirst := (a.l < b.l)
        L := leftFirst ? a : b
        R := leftFirst ? b : a
        hL := leftFirst ? actualA : actualB
        hR := leftFirst ? actualB : actualA
        outerL := Min(a.l, b.l), outerR := Max(a.r, b.r)
        rightOver := hR.right - outerR
        leftOver := outerL - hL.left
        if (rightOver > 0) {
            ; The right window insists on being wider than its half. Anchor
            ; its right edge and take the extra width from the left window.
            edge := Max(L.l + MIN_W, outerR - (hR.right - hR.left))
            L.l := outerL, L.r := edge
            R.l := edge, R.r := outerR
        } else if (leftOver > 0) {
            edge := Min(R.r - MIN_W, outerL + (hL.right - hL.left))
            L.l := outerL, L.r := edge
            R.l := edge, R.r := outerR
        } else {
            overlap := hL.right - hR.left
            if (overlap > 0) {
                overL := hL.right - L.r, overR := L.r - hR.left
                edge := overL >= overR ? hL.right : hR.left
                edge := Max(L.l + MIN_W, Min(edge, R.r - MIN_W))
                L.r := edge, R.l := edge
            }
        }
    } else {
        topFirst := (a.t < b.t)
        T := topFirst ? a : b
        B := topFirst ? b : a
        vT := topFirst ? actualA : actualB
        vB := topFirst ? actualB : actualA
        outerT := Min(a.t, b.t), outerB := Max(a.b, b.b)
        bottomOver := vB.bottom - outerB
        topOver := outerT - vT.top
        if (bottomOver > 0) {
            edge := Max(T.t + MIN_H, outerB - (vB.bottom - vB.top))
            T.t := outerT, T.b := edge
            B.t := edge, B.b := outerB
        } else if (topOver > 0) {
            edge := Min(B.b - MIN_H, outerT + (vT.bottom - vT.top))
            T.t := outerT, T.b := edge
            B.t := edge, B.b := outerB
        } else {
            overlap := vT.bottom - vB.top
            if (overlap > 0) {
                overT := vT.bottom - T.b, overB := T.b - vB.top
                edge := overT >= overB ? vT.bottom : vB.top
                edge := Max(T.t + MIN_H, Min(edge, B.b - MIN_H))
                T.b := edge, B.t := edge
            }
        }
    }
}


; Place a split pair, then reconcile their real edges with the slots.
; Rect objects are mutated in place so callers can track the final size.
FitSplitPair(hwndA, a, hwndB, b) {
    SetWindowPosRect(hwndA, a.l, a.t, a.r - a.l, a.b - a.t)
    SetWindowPosRect(hwndB, b.l, b.t, b.r - b.l, b.b - b.t)
    Loop 2 {
        ResolveSplitSizes(a, b, VisibleRect(hwndA), VisibleRect(hwndB))
        SetWindowPosRect(hwndA, a.l, a.t, a.r - a.l, a.b - a.t)
        SetWindowPosRect(hwndB, b.l, b.t, b.r - b.l, b.b - b.t)
    }
}
