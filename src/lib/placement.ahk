; OpenHere — placement module
; Part of the v1.0.0 module split. See src/OpenHere.ahk.

; ------------------------------------------------------------
; Decision filter — is this hwnd a real app window we manage?
; ------------------------------------------------------------
; returns true = manageable. Rejections are STABLE (ghost/shell — safe
; to mark seen) unless the failure is a TRANSIENT birth state (cloaked
; / titleless / tiny), in which case &transientRej is set: the caller
; queues an escalating retry chain and, if the chain exhausts, releases
; the seen-mark so the sweep re-offers the window instead of the
; verdict becoming permanent.
IsManageableWindow(hwnd, isRetry := false, &transientRej := false, fromHook := false) {
    global gSeen, SHELL_CLASSES, SHELL_PROCESSES

    ; the hook is authoritative: a SHOW event is news even for a window
    ; a previous transient state already marked seen. The sweep stays
    ; seen-gated (it is only the backstop).
    if !isRetry && !fromHook && gSeen.Has(hwnd)
        return false
    if !hwnd || !DllCall("IsWindow", "ptr", hwnd)
        return false
    if !DllCall("IsWindowVisible", "ptr", hwnd, "int")
        return false
    ; Popups and translate bubbles are small and often appear mid-creation.
    ; Snapping one into a full cell (which Edge then undoes) is the visible
    ; bouncing. Treat a tiny window as a birth state and retry it instead.
    rc := VisibleRect(hwnd)
    wa := MonitorWorkArea(MonitorFromHwnd(hwnd))
    if ((rc.right - rc.left) * (rc.bottom - rc.top)
        < 0.08 * (wa.right - wa.left) * (wa.bottom - wa.top)) {
        transientRej := true
        return false
    }
    ; top-level only
    if DllCall("GetAncestor", "ptr", hwnd, "uint", GA_ROOT, "ptr") != hwnd
        return false
    ; unowned — owned dialogs follow their parent app
    if DllCall("GetWindow", "ptr", hwnd, "uint", GW_OWNER, "ptr")
        return false
    ; On another virtual desktop (COM-detected): a stable skip, not a
    ; birth state — no retry chain. When COM is unavailable (-1) the
    ; cloaked check below covers it as transient, as before.
    if (WindowOnCurrentDesktop(hwnd) = 0)
        return false
    ; cloaked windows are mid-launch — transient, not a ghost verdict
    cloaked := 0
    DllCall("dwmapi\DwmGetWindowAttribute", "ptr", hwnd, "uint", DWMWA_CLOAKED,
            "uint*", &cloaked, "uint", 4, "int")
    if (cloaked != 0) {
        transientRej := true
        return false
    }
    exStyle := DllCall("GetWindowLongPtrW", "ptr", hwnd, "int", GWL_EXSTYLE, "ptr")
    if (exStyle & WS_EX_TOOLWINDOW) || (exStyle & WS_EX_NOACTIVATE)
        return false
    ; XAML apps (Win11 notepad etc.) show the window before setting
    ; their title — transient too
    if DllCall("GetWindowTextLengthW", "ptr", hwnd, "int") = 0 {
        transientRej := true
        return false
    }

    cls := WinGetClass(hwnd)
    for ignore in SHELL_CLASSES
        if (StrCompare(cls, ignore, false) = 0)
            return false
    ; content-island bridge/ghost windows (XAML/WinUI plumbing that
    ; surfaces as top-level windows) — prefix match, future-proof
    if (SubStr(cls, 1, 13) = "Microsoft.UI." || SubStr(cls, 1, 11) = "Windows.UI.")
        return false
    if (cls = "InputNonClientPointerSource" || cls = "NotepadTextBox")
        return false

    proc := StrLower(WinGetProcessName(hwnd))
    for ignore in SHELL_PROCESSES
        if (proc = ignore)
            return false
    if (proc = StrLower(A_ScriptName))       ; never manage ourselves
        return false
    return true
}


IsBrowserProc(proc) {
    global BROWSER_PROCS
    for p in BROWSER_PROCS
        if (proc = p)
            return true
    return false
}


; ------------------------------------------------------------
; Placement bookkeeping.
;
; A window is placed exactly once. Browsers fire SHOW again when the
; first tab paints, when a popup closes and when the window comes back
; from the taskbar. Placing it a second time moved it into the NEXT
; free cell — the hopping the user reports. The pid guards against a
; recycled window handle pointing at a different app.
; ------------------------------------------------------------
MarkPlaced(hwnd, mon, desired) {
    global gPlaced
    pid := 0
    DllCall("GetWindowThreadProcessId", "ptr", hwnd, "uint*", &pid, "uint")
    gPlaced[hwnd] := {pid: pid, mon: mon,
                      desired: IsObject(desired)
                          ? {l: desired.l, t: desired.t, r: desired.r, b: desired.b}
                          : ""}
}


AlreadyPlaced(hwnd) {
    global gPlaced
    if !gPlaced.Has(hwnd)
        return false
    pid := 0
    DllCall("GetWindowThreadProcessId", "ptr", hwnd, "uint*", &pid, "uint")
    if (gPlaced[hwnd].pid != pid) {          ; the handle was recycled
        gPlaced.Delete(hwnd)
        return false
    }
    return true
}


PrunePlaced() {
    global gPlaced, gUserShape, gSplitAt, gWarmupSeen
    for hwnd in gPlaced.Clone()
        if !DllCall("IsWindow", "ptr", hwnd)
            gPlaced.Delete(hwnd)
    for hwnd in gWarmupSeen.Clone()
        if !DllCall("IsWindow", "ptr", hwnd)
            gWarmupSeen.Delete(hwnd)
    for hwnd in gUserShape.Clone()
        if !DllCall("IsWindow", "ptr", hwnd)
            gUserShape.Delete(hwnd)
    ; gSplitAt was never pruned: its entries grew without bound and a
    ; recycled handle inherited a dead window's split cooldown.
    for hwnd in gSplitAt.Clone()
        if !DllCall("IsWindow", "ptr", hwnd)
            gSplitAt.Delete(hwnd)
}


; ------------------------------------------------------------
; The user's own moves win.
;
; Windows sends no "a human did this" message, but the mouse button is
; held while a window is dragged or resized. When the window under the
; cursor changes shape while that button is down, the change came from
; the user, not from the app. Drop the hold on that window: the size
; the user gave it is the new normal, and the restore path has to
; remember it, so a later maximize/restore comes back to that shape.
; ------------------------------------------------------------
WatchUserShape() {
    global gUserShape, gDragActive
    try WatchUserShapeNow()
    catch Error as err {
        Log("user-shape watch failed: " err.Message)
    }
}


WatchUserShapeNow() {
    global gUserShape, gDragActive
    ; The title-bar drag has its own handling (drop on a cell, split the
    ; owner). Stay out of its way.
    if gDragActive
        return
    if !GetKeyState("LButton", "P")
        return
    ; The window under the cursor: the one being dragged or resized.
    pt := CursorPoint()
    packed := (pt.y << 32) | (pt.x & 0xFFFFFFFF)
    h := DllCall("WindowFromPoint", "int64", packed, "ptr", 0, "uint", 0, "int")
    if h {
        root := DllCall("GetAncestor", "ptr", h, "uint", GA_ROOT, "ptr")
        if root
            CheckUserShape(root)
    }
    ; The window being resized also takes the foreground, even when the
    ; cursor sits on its invisible border and WindowFromPoint misses it.
    ; But foreground alone is not evidence: an app resizing itself while
    ; the user merely holds the button down elsewhere (selecting text)
    ; must not be recorded as a user resize. Require the cursor at the
    ; foreground window's frame (with resize-border slack).
    fg := DllCall("GetForegroundWindow", "ptr")
    if (fg && fg != A_ScriptHwnd) {
        rcF := VisibleRect(fg)
        if (PointNearRect(pt.x, pt.y, rcF, 12))
            CheckUserShape(fg)
    }
}


PointNearRect(x, y, rc, pad) {
    return (x >= rc.left - pad && x <= rc.right + pad
        && y >= rc.top - pad && y <= rc.bottom + pad)
}


; One window's shape changed while the mouse button was held: the user
; did that, not the app.
CheckUserShape(hwnd) {
    global gUserShape
    if (hwnd = A_ScriptHwnd)
        return
    if (!gUserShape.Has(hwnd) && !AlreadyPlaced(hwnd))
        return
    ; WindowRect is always live; the DWM frame bounds can lag behind after
    ; a display change, and a stale shape would hide the user's resize.
    rc := WindowRect(hwnd)
    last := gUserShape.Has(hwnd) ? gUserShape[hwnd] : rc
    gUserShape[hwnd] := rc
    if (rc.left = last.left && rc.top = last.top
        && rc.right = last.right && rc.bottom = last.bottom)
        return
    ; The shape changed under the user's hand.
    if (DropHold(hwnd))
        Log("user resized " hwnd "; dropping its hold")
    RememberShape(hwnd, VisibleRect(hwnd))
}


; A window the user shaped by hand keeps that shape: the restore path
; brings it back here after a maximize.
RememberShape(hwnd, rc) {
    global gMaxState
    if (!gMaxState.Has(hwnd))
        return
    st := gMaxState[hwnd]
    st.desired := {l: rc.left, t: rc.top, r: rc.right, b: rc.bottom}
}


; ------------------------------------------------------------
; Protected monitors: never snap new windows onto a monitor that is
; already fully occupied — a fullscreen/maximized window (covers >=95%
; of the FULL rect, taskbar included) or a media player covering >=70%.
; If every monitor is protected, new windows are left where Windows
; puts them.
; ------------------------------------------------------------
MonitorProtected(mon, excludeHwnd) {
    global
    mi := Buffer(40, 0)
    NumPut("UInt", 40, mi, 0)
    DllCall("GetMonitorInfoW", "ptr", mon, "ptr", mi, "ptr")
    l := NumGet(mi, 4, "Int"), t := NumGet(mi, 8, "Int")
    r := NumGet(mi, 12, "Int"), b := NumGet(mi, 16, "Int")
    ; Measure cover against the work area, not the full rect: a maximized
    ; window covers the work area exactly but only ~92% of the full rect
    ; when the taskbar is thick, which missed the 95% test entirely.
    wa := MonitorWorkArea(mon)
    fullArea := (wa.right - wa.left) * (wa.bottom - wa.top)
    l := wa.left, t := wa.top, r := wa.right, b := wa.bottom

    for hwnd in WinGetList() {
        if (hwnd = excludeHwnd)
            continue
        if !DllCall("IsWindowVisible", "ptr", hwnd, "int")
            continue
        if (WinGetMinMax(hwnd) = -1)
            continue
        cloaked := 0
        DllCall("dwmapi\DwmGetWindowAttribute", "ptr", hwnd, "uint", DWMWA_CLOAKED,
                "uint*", &cloaked, "uint", 4, "int")
        if (cloaked != 0)
            continue
        exStyle := DllCall("GetWindowLongPtrW", "ptr", hwnd, "int", GWL_EXSTYLE, "ptr")
        if (exStyle & WS_EX_TOOLWINDOW)
            continue
        cls := WinGetClass(hwnd)
        shellCls := false
        for ig in SHELL_CLASSES
            if (StrCompare(cls, ig, false) = 0) {
                shellCls := true
                break
            }
        if shellCls
            continue
        if (MonitorFromHwnd(hwnd) != mon)
            continue
        rc := VisibleRect(hwnd)
        ol := Max(rc.left, l), ot := Max(rc.top, t)
        orr := Min(rc.right, r), ob := Min(rc.bottom, b)
        if (orr <= ol || ob <= ot)
            continue
        cover := (orr - ol) * (ob - ot) / fullArea
        if (cover >= 0.95)
            return true
        proc := StrLower(WinGetProcessName(hwnd))
        if (gMediaProcs.Has(proc) && cover >= 0.70)
            return true
    }
    return false
}


; ------------------------------------------------------------
; The screen an app's other window is on.
;
; Windows Terminal opens a new window from the running instance, on
; whatever screen Windows feels like. The app's other window says
; where the user actually works — that is where the new window
; belongs. Following the cursor instead would scatter the app's
; windows over the screens and can drop one on the main screen.
; ------------------------------------------------------------
InstanceWindowMonitor(hwnd) {
    global gLastActive
    pid := 0
    DllCall("GetWindowThreadProcessId", "ptr", hwnd, "uint*", &pid, "uint")
    if !pid
        return 0
    mon := 0, bestAt := -1
    for h in WinGetList() {
        if (h = hwnd)
            continue
        if !DllCall("IsWindowVisible", "ptr", h, "int")
            continue
        if (WinGetMinMax(h) = -1)
            continue
        other := 0
        DllCall("GetWindowThreadProcessId", "ptr", h, "uint*", &other, "uint")
        if (other != pid)
            continue
        at := gLastActive.Has(h) ? gLastActive[h] : 0
        if (at >= bestAt) {
            bestAt := at
            mon := MonitorFromHwnd(h)
        }
    }
    return mon
}


; ------------------------------------------------------------
; Placement
; ------------------------------------------------------------
; Effective placement mode for a monitor: [monitors] preset wins over
; the global [general] placement. "never" is handled by the caller.
MonitorPlacementMode(monIdx) {
    global gMonitorModes, gPlacement
    if (gMonitorModes.Has(monIdx))
        return gMonitorModes[monIdx]
    return gPlacement
}


MoveToMonitor(hwnd, targetMon, isRetry := false, mode := "") {
    global gPlacement
    placeMode := (mode != "") ? mode : gPlacement
    wa := MonitorWorkArea(targetMon)
    Log("MoveToMonitor " hwnd " mon=" Hex(targetMon) " retry=" isRetry)
    waW := wa.right - wa.left
    waH := wa.bottom - wa.top

    minmax := WinGetMinMax(hwnd)
    rc := VisibleRect(hwnd)
    winW := rc.right - rc.left
    winH := rc.bottom - rc.top
    hasCaption := (DllCall("GetWindowLongPtrW", "ptr", hwnd, "int", -16, "ptr") & WS_CAPTION) != 0

    if (!hasCaption && winW >= waW && winH >= waH) {
        ; borderless fullscreen — cover the whole target monitor
        SetWindowPosRect(hwnd, wa.left, wa.top, waW, waH)
        Log("moved fullscreen " hwnd " -> monitor " Hex(targetMon))
        return "none"
    }

    if (minmax = 1) {
        ; maximized birth state
        occ := CollectOccupied(targetMon, hwnd, wa)
        grid := DetectGrid(occ, wa)
        if (placeMode = "snap")
            Log("maximized newborn " hwnd ": occ=" occ.Length " grid=" GridName(grid))
        if (placeMode = "snap" && grid != "") {
            regions := FreeRegions(GridCells(grid, wa), occ, GridAllowsMerge(grid, wa))
            for region in regions {
                WinRestoreGuarded(hwnd)
                SetWindowPosRect(hwnd, region.l, region.t, region.r - region.l, region.b - region.t)
                Log("snapped maximized " hwnd " into " GridName(grid) " free region")
                return {l: region.l, t: region.t, r: region.r, b: region.b}
            }
        }
        if (placeMode != "snap" || MonitorFromHwnd(hwnd) != targetMon) {
            ; keep it maximized, but on the target monitor
            WinRestoreGuarded(hwnd)
            rc := VisibleRect(hwnd)
            winW := rc.right - rc.left
            winH := rc.bottom - rc.top
            x := wa.left + (waW - winW) // 2
            y := wa.top + (waH - winH) // 2
            SetWindowPosRect(hwnd, x, y, winW, winH)
            DllCall("ShowWindow", "ptr", hwnd, "int", SW_MAXIMIZE, "int")
            Log("re-maximized " hwnd " on monitor " Hex(targetMon))
            return ""
        }
        Log("left maximized on target (no grid among " occ.Length " windows)")
        return ""
    }

    if (minmax = -1) {
        ; explorer/XAML newborns can still be mid-creation at show time
        ; and report iconic before settling into maximized — one deferred
        ; re-check, then leave them alone if genuinely minimized
        if !isRetry
            QueueDeferred(hwnd, "retry")
        return "none"
    }

    ; snap: fill the next free slot, otherwise apply crowded-viewport rules
    if (placeMode = "snap") {
        proc := StrLower(WinGetProcessName(hwnd))
        isBrowser := IsBrowserProc(proc)
        occAll := CollectOccupied(targetMon, hwnd, wa)
        occ := occAll
        if !isBrowser {
            occ := []
            for w in occAll
                if !w.isBrowser
                    occ.Push(w)
        }
        ; Every window is an obstacle, including browsers — a non-browser app
        ; just may not SPLIT a browser, it still must not land on top of one.
        grid := DetectGrid(occAll, wa)
        Log("snap check " hwnd ": occ=" occAll.Length " eligible=" occ.Length
            " grid=" GridName(grid) " browser=" isBrowser
            " viewport=" (wa.right - wa.left >= wa.bottom - wa.top ? "horizontal" : "vertical"))
        if (grid != "") {
            ; The free space is a region: an empty bottom row of a 2x3 grid
            ; is one 1/3 slot, not two 1/6 cells. A window that lands
            ; there fills the whole empty part.
            regions := FreeRegions(GridCells(grid, wa), occAll, GridAllowsMerge(grid, wa))
            for region in regions {
                SetWindowPosRect(hwnd, region.l, region.t, region.r - region.l, region.b - region.t)
                Log("snapped " hwnd " into " GridName(grid) " free region"
                    " (" region.l "," region.t "->" region.r "," region.b ")")
                return {l: region.l, t: region.t, r: region.r, b: region.b, kind: "cell"}
            }
        }

        ; No free cell. Past the window limit, use the overlapping mechanism.
        if (occAll.Length >= MAX_WINDOWS) {
            spot := FindSmallSpot(wa, occAll)
            SetWindowPosRect(hwnd, spot.l, spot.t, spot.r - spot.l, spot.b - spot.t, false)
            Log("crowded (" occAll.Length " windows) — overlapping small window at " spot.l "," spot.t)
            return {l: spot.l, t: spot.t, r: spot.r, b: spot.b, kind: "overlap"}
        }

        ; Otherwise split the oldest untouched eligible window in half.
        target := FindSplitTarget(occ, isBrowser, wa)
        if (target) {
            gSplitAt[target.hwnd] := A_TickCount
            tw := target.r - target.l, th := target.b - target.t
            if (tw >= th) {
                half := tw // 2
                keep := {l: target.l, t: target.t, r: target.l + half, b: target.b}
                spot := {l: target.l + half, t: target.t, r: target.r, b: target.b}
            } else {
                half := th // 2
                keep := {l: target.l, t: target.t, r: target.r, b: target.t + half}
                spot := {l: target.l, t: target.t + half, r: target.r, b: target.b}
            }
            ; Windows with a minimum size keep theirs; the partner gives up
            ; the overlap so the two still fit inside the original slot.
            origT := {l: target.l, t: target.t, r: target.r, b: target.b}
            FitSplitPair(target.hwnd, keep, hwnd, spot)
            if (SplitSpotTooSmall(spot, wa) || SplitSpotTooSmall(keep, wa)) {
                ; The partner's minimum squeezed the newcomer into a
                ; sliver. Give the partner its slot back and place the
                ; newcomer small instead of shipping an unusable strip
                ; (which restore would then keep re-applying).
                SetWindowPosRect(target.hwnd, origT.l, origT.t, origT.r - origT.l, origT.b - origT.t)
                TrackPlacement(target.hwnd, targetMon, origT)
                MarkPlaced(target.hwnd, targetMon, origT)
                if (gSplitAt.Has(target.hwnd))
                    gSplitAt.Delete(target.hwnd)   ; no split happened after all
                spot2 := FindSmallSpot(wa, occAll)
                SetWindowPosRect(hwnd, spot2.l, spot2.t, spot2.r - spot2.l, spot2.b - spot2.t, false)
                Log("crowded — split squeezed newcomer to a sliver; restored partner, small fallback at " spot2.l "," spot2.t)
                return {l: spot2.l, t: spot2.t, r: spot2.r, b: spot2.b, kind: "small"}
            }
            ; The partner just gave up half its slot. Hold that too, or the
            ; app restores its old size and the two windows overlap again.
            ; An app that arranges itself is left alone — holding it would
            ; start a fight over its own size.
            TrackPlacement(target.hwnd, targetMon, keep)
            MarkPlaced(target.hwnd, targetMon, keep)
            if (!IsSelfManagingProc(target.proc))
                ScheduleReassert(target.hwnd, targetMon, 2, keep, 2)
            Log("crowded — split " target.hwnd " with " hwnd
                " -> " keep.l "," keep.t "->" keep.r "," keep.b
                " / " spot.l "," spot.t "->" spot.r "," spot.b)
            return {l: spot.l, t: spot.t, r: spot.r, b: spot.b, kind: "split"}
        }

        ; Nothing eligible to split: small, non-overlapping window.
        spot := FindSmallSpot(wa, occAll)
        SetWindowPosRect(hwnd, spot.l, spot.t, spot.r - spot.l, spot.b - spot.t, false)
        Log("crowded — small fallback at " spot.l "," spot.t)
        return {l: spot.l, t: spot.t, r: spot.r, b: spot.b, kind: "small"}
    }

    ; normal window: center in the target work area
    x := wa.left + (waW - winW) // 2
    y := wa.top + (waH - winH) // 2
    x := Max(x, wa.left)
    y := Max(y, wa.top)
    SetWindowPosRect(hwnd, x, y, winW, winH, false)   ; centered, not tiled: keep native rounding
    Log("moved " hwnd " -> " x "," y " on monitor " Hex(targetMon))
    return {l: x, t: y, r: x + winW, b: y + winH}
}


; ------------------------------------------------------------
; Re-assert: apps undo placements — they restore their own saved
; geometry, or maximize themselves right after showing. Hold the
; slot we chose, but gently.
;
; Every correction is a visible jump, and an app that argues back for
; eight seconds looks exactly like "bouncing". So: check three times,
; correct at most twice, and stop as soon as the window is where we
; want it. The first check waits for the app's late restore; the later
; ones only confirm that it stayed put.
;
; attempt = corrections still allowed, checks = confirmations left
; desired = {l,t,r,b} rect, "" = maximized on the target monitor,
; "none" = nothing to hold.
; ------------------------------------------------------------
ScheduleReassert(hwnd, targetMon, attempt, desired, checks := 3) {
    global gPending
    static delays := [1200, 1500, 2000]
    delay := delays[Max(1, Min(delays.Length, 4 - checks))]
    ; A newer hold replaces an older one for the same window: a window
    ; that got split has a new shape, and the old hold would pull it
    ; back to the slot it no longer owns.
    for item in gPending {
        if (item.hwnd = hwnd && item.kind = "reassert") {
            item.mon := targetMon
            item.attempt := attempt
            item.desired := desired
            item.checks := checks
            item.at := A_TickCount
            item.delay := delay
            return
        }
    }
    QueueDeferred(hwnd, "reassert", targetMon, attempt, desired, delay, checks)
}


; deferred work runs from one persistent watchdog timer — one-shot
; SetTimer closures proved unreliable when created inside hook callbacks
QueueDeferred(hwnd, kind, targetMon := 0, attempt := 0, desired := "", delay := 400, checks := 0, pid := 0) {
    global gPending
    for item in gPending {
        if (item.hwnd = hwnd && item.kind = kind) {
            ; Already queued: refresh the parameters instead of dropping
            ; the new attempt/delay. Silently discarding them froze
            ; whichever retry chain landed first and could exhaust it.
            ; Exception: a retry chain's attempt never goes DOWN — a
            ; fresh hook SHOW re-queuing attempt 1 must not postpone
            ; exhaustion (and the seen-mark release) forever.
            item.mon := targetMon
            item.attempt := (kind = "retry") ? Max(item.attempt, attempt) : attempt
            item.desired := desired
            item.delay := delay
            item.checks := checks
            if (pid)
                item.pid := pid
            item.at := A_TickCount
            return
        }
    }
    gPending.Push({hwnd: hwnd, kind: kind, at: A_TickCount, delay: delay,
                   mon: targetMon, attempt: attempt, desired: desired,
                   checks: checks, pid: pid})
}


; ------------------------------------------------------------
; What may stop a hold from correcting a window.
;
; A hold that fires while the user is expanding a window undoes the
; expansion: the window jumps back to its cell and the user has to do
; it again, and again. Two rules keep OpenHere out of the way:
;
;   - a maximized window is never pulled back out of maximize. The user
;     expanded it on purpose (or the app did); the restore path puts it
;     back in the grid when it comes out of the maximized state.
;   - a window the user is moving or resizing right now is left alone.
;
; "" means the hold may act.
; mouseDown: -1 asks Windows whether the mouse button is held, 0/1 force it.
; ------------------------------------------------------------
HoldBlockedReason(hwnd, desired, mm := -99, mouseDown := -1) {
    if (mm = -99) {
        if !DllCall("IsWindow", "ptr", hwnd, "int")
            return ""
        mm := WinGetMinMax(hwnd)
    }
    ; A minimized window's rect never matches its slot, and moving it is
    ; pointless: skip the check instead of burning a re-assert attempt on
    ; it (and SetWindowPos-ing a minimized window).
    if (mm = -1)
        return "minimized"
    if (desired != "") {
        ; The window sits in a slot, but the user (or the app) maximized
        ; it. Un-maximizing it here is the "it keeps going back to half
        ; screen" complaint.
        if (mm = 1)
            return "maximized"
    } else {
        ; The window was left maximized on this monitor. A restore (by
        ; the user or by the app) is a decision we must not overrule.
        if (mm != 1)
            return "restored by the user"
    }
    ; The mouse button is down: the user is dragging a window edge or
    ; the title bar right now. Moving the window under their hand is
    ; what makes a manual resize snap back.
    if (mouseDown = -1)
        mouseDown := GetKeyState("LButton", "P")
    if (mouseDown)
        return "user is dragging"
    return ""
}


; The app keeps its own geometry (a minimum size larger than its slot):
; remember the shape it actually took so tidy/restore stop fighting it
; forever. Conversion: VisibleRect uses left/top/right/bottom, tracked
; desired rects use l/t/r/b.
AcceptActualGeometry(hwnd, mon) {
    rc := VisibleRect(hwnd)
    actual := {l: rc.left, t: rc.top, r: rc.right, b: rc.bottom}
    TrackPlacement(hwnd, mon, actual)
    MarkPlaced(hwnd, mon, actual)
}


; Forget the holds on a window: the user took it over.
DropHold(hwnd) {
    global gPending
    remaining := []
    dropped := false
    for item in gPending {
        if (item.hwnd = hwnd && (item.kind = "reassert" || item.kind = "tidy")) {
            dropped := true
            continue
        }
        remaining.Push(item)
    }
    gPending := remaining
    return dropped
}


Reassert(hwnd, targetMon, attempt, desired, checks := 1) {
    global
    if !DllCall("IsWindow", "ptr", hwnd)
        return
    ; The user moved the window to another monitor (Win+Shift+arrow, a drag
    ; to the other screen). Pulling it back would be the "keeps moving back"
    ; behaviour — leave it where the user put it.
    if (MonitorFromHwnd(hwnd) != targetMon) {
        Log("window " hwnd " moved to another monitor; not re-asserting")
        return
    }
    blocked := HoldBlockedReason(hwnd, desired)
    if blocked {
        Log("hold on " hwnd " skipped (" blocked ")")
        return
    }
    if (desired = "") {
        ok := (WinGetMinMax(hwnd) = 1 && MonitorFromHwnd(hwnd) = targetMon)
    } else {
        cur := VisibleRect(hwnd)
        ok := (WinGetMinMax(hwnd) != 1
            && Abs(cur.left - desired.l) <= 3 && Abs(cur.top - desired.t) <= 3
            && Abs(cur.right - desired.r) <= 3 && Abs(cur.bottom - desired.b) <= 3)
    }
    if ok {
        ; Keep watching: the app may restore its geometry a moment after
        ; this check, and a window that was correct here can drift later.
        if (checks > 1)
            ScheduleReassert(hwnd, targetMon, attempt, desired, checks - 1)
        return
    }
    if (attempt <= 0) {
        Log("app keeps its own geometry for " hwnd
            " (" WinGetProcessName(hwnd) "); letting it have it")
        if (desired != "")
            AcceptActualGeometry(hwnd, targetMon)
        return
    }
    Log("app undid the placement; re-asserting " hwnd " ("
        WinGetProcessName(hwnd) ")")
    if (desired != "") {
        if (WinGetMinMax(hwnd) = 1)
            WinRestoreGuarded(hwnd)
        SetWindowPosRect(hwnd, desired.l, desired.t, desired.r - desired.l, desired.b - desired.t)
    } else {
        wa := MonitorWorkArea(targetMon)
        WinRestoreGuarded(hwnd)
        rc := VisibleRect(hwnd)
        x := wa.left + ((wa.right - wa.left) - (rc.right - rc.left)) // 2
        y := wa.top + ((wa.bottom - wa.top) - (rc.bottom - rc.top)) // 2
        SetWindowPosRect(hwnd, x, y, rc.right - rc.left, rc.bottom - rc.top)
        DllCall("ShowWindow", "ptr", hwnd, "int", SW_MAXIMIZE, "int")
    }
    if (checks > 1)
        ScheduleReassert(hwnd, targetMon, attempt - 1, desired, checks - 1)
}


; ------------------------------------------------------------
; The decision itself
; ------------------------------------------------------------
HandleWindow(hwnd, isRetry := false, fromHook := false, retryAttempt := 0) {
    global gSeen, gRules, gEnabled, gPlacement, gPlaceAt, gTransientCycles

    ; A browser can fire several SHOW events for one window (tabs, popups,
    ; translate bubbles). Re-placing on each one is the visible "bouncing and
    ; readjusting". Give a window a short cooldown after its placement.
    if (!isRetry && gPlaceAt.Has(hwnd) && A_TickCount - gPlaceAt[hwnd] < 1800)
        return

    ; Already placed by us? Then never place it again. A second SHOW (the
    ; first tab painting, a popup closing, the window coming back from the
    ; taskbar) used to move the window into the NEXT free cell — that is
    ; the hopping the user reports. The slot it already owns stays its
    ; own; putting a maximized window back is a separate path.
    if (AlreadyPlaced(hwnd)) {
        Log("window " hwnd " was already placed; leaving it where it is")
        return
    }

    ; A window that already existed at startup is the user's, exactly
    ; where they had it. The sweep respects that via gSeen, but the hook
    ; bypasses the seen check — and a pre-existing window fires SHOW
    ; again when restored from the taskbar, which in snap mode used to
    ; yank it into a free cell. Warmup-seen + never placed by us =
    ; leave it alone, on EVERY entry path (hook, sweep, anything but a
    ; retry, which only exists past this gate). (A manual drag or snap
    ; marks it placed, which the AlreadyPlaced check above wins over.)
    if (!isRetry && IsWarmupWindow(hwnd)) {
        Log("window " hwnd " existed at startup; leaving it where it is")
        return
    }

    ; mark seen on FIRST encounter: every window is processed once by
    ; the hook or the sweep (rejected ghosts included). Retries re-enter
    ; with isRetry=true (no mark); hook events re-enter with
    ; fromHook=true (seen-check bypassed — SHOW is always news).
    transientRej := false
    ok := IsManageableWindow(hwnd, isRetry, &transientRej, fromHook)
    if !isRetry
        gSeen[hwnd] := true
    if transientRej {
        ; Birth state (cloaked/titleless/tiny): keep the seen-mark while
        ; the escalating retry chain runs (the sweep must not spin on it)
        ; — the hook's SHOW event usually lands first anyway. But if the
        ; chain exhausts (~12s of retries), release the seen-mark: a
        ; slow-launching app cloaked longer than that would otherwise be
        ; skipped by the sweep forever, seen-marked for a birth state
        ; that has long passed. The sweep re-offers it, which re-marks
        ; seen and starts a fresh chain; each cycle only re-checks, it
        ; never moves the window.
        if (retryAttempt < 4)
            QueueDeferred(hwnd, "retry", 0, retryAttempt + 1, "", 400 * 2 ** (retryAttempt + 1))
        else {
            ; Cap the release cycles: a legitimately tiny window would
            ; otherwise loop seen -> retries -> release -> sweep forever.
            cycles := (gTransientCycles.Has(hwnd) ? gTransientCycles[hwnd] : 0) + 1
            gTransientCycles[hwnd] := cycles
            if (cycles <= 3) {
                if (gSeen.Has(hwnd))
                    gSeen.Delete(hwnd)
                Log("window " hwnd " still in a birth state after retries; releasing its seen-mark for the sweep (cycle " cycles ")")
            } else {
                Log("window " hwnd " still in a birth state after retries; keeping seen-mark (cycle cap reached)")
            }
        }
        return
    }
    if !ok
        return
    if (gSeen.Count > 400)
        PruneSeen()
    if !gEnabled
        return

    proc := StrLower(WinGetProcessName(hwnd))
    rule := gRules.Has(proc) ? gRules[proc] : "cursor"

    targetMon := 0
    isSpawn := false
    if (rule = "never")
        return
    else if (rule = "cursor") {
        ; A window the running instance spawned belongs to that app's
        ; session: it stays on the screen the app's other window is on
        ; instead of following the cursor onto another screen. That also
        ; keeps the main screen clean — a spawn only lands there when the
        ; app itself lives there.
        if IsSpawnAppProc(proc) {
            spawnMon := InstanceWindowMonitor(hwnd)
            if spawnMon {
                targetMon := spawnMon
                isSpawn := true
                Log("spawn of " proc ": staying with the app on " Hex(spawnMon)
                    " (main screen=" Hex(PrimaryMonitor()) ")")
            }
        }
        if !targetMon {
            pt := CursorPoint()
            targetMon := MonitorFromPointPacked(pt.x, pt.y)
        }
    } else if (SubStr(rule, 1, 8) = "monitor:") {
        n := Integer(SubStr(rule, 9))
        mons := MonitorList()
        if (n >= 1 && n <= mons.Length)
            targetMon := mons[n]
        else
            Log("monitor:" n " does not exist (" mons.Length " monitors)")
    } else {
        Log("unknown rule '" rule "' for " proc)
    }

    if !targetMon
        return
    ; Per-monitor preset ([monitors] in the ini) wins over the global
    ; placement mode for this target screen.
    monMode := MonitorPlacementMode(MonitorIndexFromHandle(targetMon))
    if (monMode = "never") {
        Log("monitor preset never for " hwnd " on " Hex(targetMon) "; leaving it where Windows put it")
        return
    }
    ; center mode skips windows already on the right monitor;
    ; snap mode still places them into a free slot
    if (MonitorFromHwnd(hwnd) = targetMon && monMode != "snap")
        return

    wasOnTarget := (MonitorFromHwnd(hwnd) = targetMon)
    if (AgentQuietApplies(proc) && !IsPopupDialog(hwnd) && IsAgentWindow(hwnd)) {
        QuietAgentWindow(hwnd, LeastCrowdedMonitor())
        return
    }
    if MonitorProtected(targetMon, hwnd) {
        ; A fullscreen game/video must not be covered by a snapped app — but
        ; leaving the window completely alone lets Windows open it on ANY
        ; monitor, so the user loses track of it. Land it on the cursor's
        ; monitor at its own size instead: right viewport, no tiling, no
        ; re-assert fighting the protected window.
        Log("target monitor protected — moving " hwnd " to viewport " Hex(targetMon) " without tiling")
        wa := MonitorWorkArea(targetMon)
        waW := wa.right - wa.left, waH := wa.bottom - wa.top
        ; Do NOT re-maximize a newborn that arrived maximized: this
        ; monitor is protected precisely because something already covers
        ; it. Re-maximizing buried that fullscreen window instead.
        if (WinGetMinMax(hwnd) = 1)
            WinRestoreGuarded(hwnd)
        rc := VisibleRect(hwnd)
        winW := rc.right - rc.left, winH := rc.bottom - rc.top
        x := wa.left + (waW - winW) // 2
        y := wa.top + (waH - winH) // 2
        if (winW < waW)
            x := Max(wa.left, Min(x, wa.right - winW))
        else
            x := wa.left
        if (winH < waH)
            y := Max(wa.top, Min(y, wa.bottom - winH))
        else
            y := wa.top
        SetWindowPosRect(hwnd, x, y, winW, winH, false)
        TrackPlacement(hwnd, targetMon, "")
        MarkPlaced(hwnd, targetMon, "")
        ; Without foregrounding, Windows leaves the taskbar button on the
        ; monitor the window was created on — exactly the "wrong taskbar"
        ; symptom. This path used to return before reaching the normal
        ; activation below.
        if gActivateOnMove && !wasOnTarget
            QueueDeferred(hwnd, "activate",,,, 350, 0, WindowPid(hwnd))
        return
    }
    Log("new window " hwnd " (" proc " / " WinGetClass(hwnd) ") rule=" rule)
    desired := MoveToMonitor(hwnd, targetMon, isRetry, monMode)
    if (desired != "none") {
        gPlaceAt[hwnd] := A_TickCount
        TrackPlacement(hwnd, targetMon, desired)
        MarkPlaced(hwnd, targetMon, desired)
    }
    if (desired != "none") {
        kind := "cell"
        if IsObject(desired) {
            if desired.HasOwnProp("kind")
                kind := desired.kind
        } else if (desired = "") {
            kind := "maximized"
        }
        ; Cell placements are usually undone by apps restoring geometry, so
        ; hold them. Split placements get a shorter hold. Small/overlap
        ; fallbacks are left alone — re-asserting them is the "keeps bumping"
        ; behaviour the user sees on a full monitor.
        ;
        ; Apps that arrange themselves are not held or tidied: OpenHere
        ; and the app would keep correcting each other (Task Manager
        ; resizes itself, and the tidy pulls it back). A spawned window
        ; belongs to the app that opened it, so it is left alone too.
        selfManaging := IsSelfManagingProc(proc) || isSpawn
        if (!selfManaging) {
            if (kind = "cell")
                ScheduleReassert(hwnd, targetMon, 2, desired, 3)
            else if (kind = "split")
                ScheduleReassert(hwnd, targetMon, 2, desired, 2)
            if (kind = "cell") {
                QueueDeferred(hwnd, "tidy", targetMon,,, 1400)
            }
        }
        ; Only foreground when we actually moved the window between monitors.
        ; Doing it for every placement sends a Win+Shift+Arrow round trip —
        ; that visibly bounces windows, especially browser popups and tabs.
        if (desired != "" && gActivateOnMove && !wasOnTarget)
            QueueDeferred(hwnd, "activate",,,, 350, 0, WindowPid(hwnd))
    }
}


PruneSeen() {
    global gSeen, gPlaceAt, gTransientCycles
    for hwnd in gSeen.Clone()
        if !DllCall("IsWindow", "ptr", hwnd)
            gSeen.Delete(hwnd)
    for hwnd, at in gPlaceAt.Clone()
        if (!DllCall("IsWindow", "ptr", hwnd) || A_TickCount - at > 60000)
            gPlaceAt.Delete(hwnd)
    for hwnd in gTransientCycles.Clone()
        if !DllCall("IsWindow", "ptr", hwnd)
            gTransientCycles.Delete(hwnd)
}


; A cold start has an empty gSeen. The WinEvent hook only reports windows
; that show AFTER it is installed, but the sweep sees the whole existing
; desktop — without priming it would treat every already-open window as
; "new" and yank them all to the cursor (then snap them into cells).
WarmupSeen() {
    global gSeen, gWarmupSeen
    for hwnd in WinGetList() {
        gSeen[hwnd] := true
        pid := 0
        DllCall("GetWindowThreadProcessId", "ptr", hwnd, "uint*", &pid, "uint")
        gWarmupSeen[hwnd] := {pid: pid}
    }
    Log("warmup: marked " gSeen.Count " pre-existing windows as seen")
}


; Did this handle belong to a window that existed at startup? Pid-guarded
; like gPlaced: a recycled handle must not inherit a dead window's
; "leave it alone" verdict.
IsWarmupWindow(hwnd) {
    global gWarmupSeen
    if !gWarmupSeen.Has(hwnd)
        return false
    pid := 0
    DllCall("GetWindowThreadProcessId", "ptr", hwnd, "uint*", &pid, "uint")
    if (pid && pid != gWarmupSeen[hwnd].pid) {     ; handle was recycled
        gWarmupSeen.Delete(hwnd)
        return false
    }
    return true
}


; safety net: the WinEvent hook occasionally misses a window show on
; this machine — sweep every 700ms and handle anything unseen. gSeen
; makes both paths idempotent.
SweepNewWindows() {
    global gSeen, gEnabled
    for hwnd in WinGetList() {
        if gSeen.Has(hwnd)
            continue
        
        if !DllCall("IsWindowVisible", "ptr", hwnd, "int")
            continue
        try HandleWindow(hwnd)
        catch Error {
            gSeen[hwnd] := true
        }
    }
}


OnWinShow(hHook, event, hwnd, idObject, idChild, eventThread, eventTime) {
    ; OBJID_WINDOW (0) with index 0 marks the window object itself
    if (idObject != 0 || idChild != 0)
        return
    try HandleWindow(hwnd, false, true)
    catch Error as err {
        ; any throw here silently drops the window — always log it
        try Log("HOOK ERROR hwnd=" hwnd ": " err.Message " in " err.What)
        gSeen[hwnd] := true
    }
}


; A destroyed window's verdicts die with it, so a recycled handle can
; never inherit a dead window's warmup/seen state (pid checks alone
; miss same-process reuse).
OnWinDestroy(hHook, event, hwnd, idObject, idChild, eventThread, eventTime) {
    global gSeen, gWarmupSeen, gTransientCycles
    if (idObject != 0 || idChild != 0)
        return
    try {
        if (gWarmupSeen.Has(hwnd))
            gWarmupSeen.Delete(hwnd)
        if (gSeen.Has(hwnd))
            gSeen.Delete(hwnd)
        if (gTransientCycles.Has(hwnd))
            gTransientCycles.Delete(hwnd)
    }
}


Watchdog() {
    global gPending, gLastActive, gDragActive
    try MaintainGroups()
    catch Error as err {
        Log("MaintainGroups failed: " err.Message " in " err.What)
    }
    try PollAgentCommands()
    catch Error as err {
        Log("PollAgentCommands failed: " err.Message " in " err.What)
    }
    try RestoreWatch()
    catch Error as err {
        Log("RestoreWatch failed: " err.Message " in " err.What)
    }
    try PrunePlaced()
    catch Error as err {
        Log("PrunePlaced failed: " err.Message " in " err.What)
    }
    fg := WinExist("A")
    if (fg && fg != A_ScriptHwnd)
        gLastActive[fg] := A_TickCount
    if (gLastActive.Count > 400)
        for h in gLastActive.Clone()
            if !DllCall("IsWindow", "ptr", h)
                gLastActive.Delete(h)
    if (gPending.Length = 0)
        return
    now := A_TickCount
    ; Settle the queue BEFORE running anything: work queued while we are
    ; running (the next re-assert of a chain, for example) has to land in
    ; the fresh queue. Rebuilding the queue at the end used to drop it.
    remaining := []
    due := []
    for item in gPending {
        if (now - item.at < item.delay) {
            remaining.Push(item)
            continue
        }
        ; A live drag must not be fought by placement work — that is the lag
        ; and the "keeps moving back" behaviour while dragging across monitors.
        if (gDragActive && (item.kind = "reassert" || item.kind = "tidy")) {
            remaining.Push(item)
            continue
        }
        due.Push(item)
    }
    gPending := remaining
    for item in due {
        ; One throwing item (a window that closed mid-loop, a dead handle
        ; in WinGetProcessName) must not abort the rest of this tick's due
        ; list — those items are already removed from the queue.
        try {
            if (item.kind = "retry") {
                HandleWindow(item.hwnd, true, false, item.attempt)
            } else if (item.kind = "restore") {
                RePlaceRestored(item.hwnd, item.mon)
            } else if (item.kind = "tidy") {
                TidyGrid(item.mon, true)
            } else if (item.kind = "hotkeys") {
                RegisterHotkeys(item.attempt)
            } else if (item.kind = "activate") {
                ActivateForTaskbar(item.hwnd, item.at, item.HasOwnProp("pid") ? item.pid : 0)
            } else {
                Reassert(item.hwnd, item.mon, item.attempt, item.desired, item.checks)
            }
        } catch Error as err {
            Log("watchdog item " item.kind " for " item.hwnd " failed: "
                err.Message " in " err.What)
        }
    }
}
