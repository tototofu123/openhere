; OpenHere — groups module
; Part of the v1.0.0 module split. See src/OpenHere.ahk.

GroupEsc() {
    global
    if gGroupMode
        CancelGroupMode()
}


RegisterHotkeys(attempt := 5) {
    global
    ok := true
    try Hotkey(gGroupHotkey, GroupHotkey)
    catch Error as err {
        ok := false
        Log("hotkey '" gGroupHotkey "' not registered: " err.Message)
    }
    try Hotkey(gSnapHotkey, SnapActiveWindow)
    catch Error as err {
        ok := false
        Log("hotkey '" gSnapHotkey "' not registered: " err.Message)
    }
    try Hotkey(gTidyHotkey, TidyNow)
    catch Error as err {
        ok := false
        Log("hotkey '" gTidyHotkey "' not registered: " err.Message)
    }
    try Hotkey(gEnabledHotkey, MenuToggleEnabled)
    catch Error as err {
        ok := false
        Log("hotkey '" gEnabledHotkey "' not registered: " err.Message)
    }
    try Hotkey(gTaskbarHotkey, RefreshActiveTaskbar)
    catch Error as err {
        ok := false
        Log("hotkey '" gTaskbarHotkey "' not registered: " err.Message)
    }
    try Hotkey(gGroupNextHotkey, GroupNextMember)
    catch Error as err {
        ok := false
        Log("hotkey '" gGroupNextHotkey "' not registered: " err.Message)
    }
    try Hotkey(gGroupPrevHotkey, GroupPrevMember)
    catch Error as err {
        ok := false
        Log("hotkey '" gGroupPrevHotkey "' not registered: " err.Message)
    }
    try Hotkey(gRaiseHotkey, RaiseActiveWindow)
    catch Error as err {
        ok := false
        Log("hotkey '" gRaiseHotkey "' not registered: " err.Message)
    }
    try Hotkey(gLowerHotkey, LowerActiveWindow)
    catch Error as err {
        ok := false
        Log("hotkey '" gLowerHotkey "' not registered: " err.Message)
    }
    try Hotkey(gSwitcherHotkey, ShowWindowSwitcher)
    catch Error as err {
        ok := false
        Log("hotkey '" gSwitcherHotkey "' not registered: " err.Message)
    }
    if (!ok && attempt > 0) {
        ; a just-killed previous instance can still hold the hotkeys
        ; for a moment — retry through the watchdog
        gPending.Push({hwnd: 0, kind: "hotkeys", at: A_TickCount, delay: 1000,
                       mon: 0, attempt: attempt - 1, desired: ""})
    }
    Log("hotkeys ready (ok=" (ok ? "1" : "0") ", attempt " (6 - attempt) "/5): group=" gGroupHotkey " snap=" gSnapHotkey " tidy=" gTidyHotkey " taskbar=" gTaskbarHotkey)
}


GroupHotkey(hkName := "") {
    global
    if gGroupMode {
        ConfirmGroup()
        return
    }
    ; Pressed on a group member: edit that group (clicks add/remove
    ; members live) instead of starting a new group.
    fg := WinExist("A")
    for grp in gGroups {
        for m in grp.members {
            if (m = fg) {
                StartGroupMode(grp)
                return
            }
        }
    }
    StartGroupMode()
}


StartGroupMode(editGrp := 0) {
    global
    if gGroupMode
        return
    gGroupMode := true
    gGroupEditGrp := editGrp
    gGroupSel := []
    gGroupBanner := Gui("-Caption +AlwaysOnTop +ToolWindow +E0x08000000 +E0x20")
    gGroupBanner.BackColor := "0B3D91"
    gGroupBanner.MarginX := 10
    gGroupBanner.MarginY := 4
    what := editGrp ? "EDITING GROUP — click windows to add/remove · " : "GROUPING — click windows to add (click again removes) · "
    gGroupBanner.Add("Text", "cFFFFFF", what gGroupHotkey " to confirm · Esc cancels")
    gGroupBanner.Show("x" (A_ScreenWidth // 2 - 260) " y8 NA")
    Log("grouping mode ON" (editGrp ? " (editing existing group)" : ""))
}


EndGroupMode() {
    global
    ClearOverlays()
    try gGroupBanner.Destroy()
    gGroupBanner := 0
    gGroupMode := false
    gGroupEditGrp := 0
}


CancelGroupMode() {
    global
    if !gGroupMode
        return
    EndGroupMode()
    Log("grouping mode cancelled")
}


; Cycle the speaker within the group containing the foreground window.
GroupCycle(dir) {
    global gGroups
    fg := WinExist("A")
    for grp in gGroups {
        for m in grp.members {
            if (m = fg) {
                n := grp.members.Length
                idx := grp.active + dir
                if (idx < 1)
                    idx := n
                else if (idx > n)
                    idx := 1
                ActivateMember(grp, idx)
                return
            }
        }
    }
}


GroupNextMember(hkName := "") {
    GroupCycle(1)
}


GroupPrevMember(hkName := "") {
    GroupCycle(-1)
}


ClearOverlays() {
    global gGroupOverlays
    for hwnd, g in gGroupOverlays
        try g.Destroy()
    gGroupOverlays := Map()
}


GroupModeClick() {
    global
        if !gGroupMode
        return
    MouseGetPos ,, &w
    Log("group-click raw w=" w)
    if !w
        return
    if (StrLower(WinGetProcessName(w)) = StrLower(WinGetProcessName(A_ScriptHwnd)))
        return                                   ; our own GUIs
    cls := WinGetClass(w)
    if (cls = "Progman" || cls = "WorkerW" || cls = "Shell_TrayWnd"
        || cls = "Shell_SecondaryTrayWnd")
        return                                   ; desktop / taskbar
    if (gGroupEditGrp) {
        ; Editing an existing group: clicks add/remove members live.
        grp := gGroupEditGrp
        for i, m in grp.members {
            if (m = w) {
                RemoveMember(grp, i)
                if (grp.members.Length >= 2) {
                    grp.needRender := true
                } else {
                    EndGroupMode()   ; group dissolved under us
                }
                return
            }
        }
        if (grp.members.Length >= 12) {
            Log("group member limit reached (12)")
            return
        }
        if (WinGetMinMax(w) = 1)
            WinRestoreGuarded(w)
        SetWindowPosRect(w, grp.cell.l, grp.cell.t, grp.cell.r - grp.cell.l, grp.cell.b - grp.cell.t)
        grp.members.Push(w)
        AddOverlay(w)
        grp.needRender := true
        Log("group member added " w " (" grp.members.Length " members)")
        return
    }
    for i, m in gGroupSel {
        if (m = w) {
            gGroupSel.RemoveAt(i)
            if gGroupOverlays.Has(w) {
                gGroupOverlays[w].Destroy()
                gGroupOverlays.Delete(w)
            }
            Log("group-select removed " w " (" gGroupSel.Length " selected)")
            return
        }
    }
    if (gGroupSel.Length >= 12) {
        Log("group-select limit reached (12)")
        return
    }
    gGroupSel.Push(w)
    AddOverlay(w)
    Log("group-select added " w " (" gGroupSel.Length " selected)")
}


AddOverlay(hwnd) {
    global gGroupOverlays
    g := Gui("-Caption +AlwaysOnTop +ToolWindow +E0x20 +E0x80000 +E0x08000000")
    g.BackColor := "00A0E9"
    rc := VisibleRect(hwnd)
    g.Show("x" (rc.left - 3) " y" (rc.top - 3) " w" (rc.right - rc.left + 6) " h" (rc.bottom - rc.top + 6) " NA")
    WinSetTransparent(110, g)
    gGroupOverlays[hwnd] := g
}


ConfirmGroup() {
    global
    if (gGroupEditGrp) {
        ; Membership was already edited live by the clicks.
        EndGroupMode()
        Log("group edit confirmed")
        return
    }
    sel := gGroupSel.Clone()
    ; A selected window may have closed or crashed since it was clicked.
    ; Moving a dead handle throws (and a dead speaker would stack every
    ; member toward 0,0), so drop dead/invisible members first.
    live := []
    for h in sel {
        if !DllCall("IsWindow", "ptr", h, "int")
            continue
        if (WinGetMinMax(h) = -1)
            continue
        live.Push(h)
    }
    sel := live
    EndGroupMode()
    if (sel.Length < 2) {
        Log("group needs 2+ windows (" sel.Length " selected) — cancelled")
        return
    }
    activeHwnd := sel[sel.Length]                ; last clicked = the speaker
    mon := MonitorFromHwnd(activeHwnd)
    wa := MonitorWorkArea(mon)

    ; home cell: the grid cell the speaker is in; if the monitor has no
    ; grid, the group stacks where the speaker is right now
    cell := ""
    occ := CollectOccupied(mon, 0, wa)
    grid := DetectGrid(occ, wa)
    if (grid != "") {
        rc := VisibleRect(activeHwnd)
        cx := (rc.left + rc.right) / 2
        cy := (rc.top + rc.bottom) / 2
        for c in GridCells(grid, wa) {
            if (cx > c.l && cx < c.r && cy > c.t && cy < c.b) {
                cell := c
                break
            }
        }
    }
    if (cell = "") {
        rc := VisibleRect(activeHwnd)
        cell := {l: rc.left, t: rc.top, r: rc.right, b: rc.bottom}
    }

    ; bring every member into the home cell — unsnapped windows
    ; get snapped by construction. The speaker moves too: sitting in
    ; the cell area with a different size would leave the stack ragged
    ; (members no longer share one rect, which the bar-follow logic
    ; in MaintainGroups relies on).
    for i, h in sel {
        if (WinGetMinMax(h) = 1)
            WinRestoreGuarded(h)
        SetWindowPosRect(h, cell.l, cell.t, cell.r - cell.l, cell.b - cell.t)
    }

    grp := {members: sel, active: sel.Length, cell: {l: cell.l, t: cell.t, r: cell.r, b: cell.b},
            gui: 0, shown: true, offset: 0, needRender: false}
    RenderBar(grp)
    gGroups.Push(grp)
    Log("group created: " sel.Length " members in cell " cell.l "," cell.t " (style " gGroupStyle ")")
}


RenderBar(grp) {
    try if (grp.gui) {
        grp.gui.Destroy()
        grp.gui := 0
    }
    n := grp.members.Length
    if (n = 0)
        return
    barW := grp.cell.r - grp.cell.l
    tabW := 110
    vis := Min(n, Max(1, (barW - 44) // tabW))
    if (grp.offset > n - vis)
        grp.offset := Max(0, n - vis)
    g := Gui("-Caption +AlwaysOnTop +ToolWindow +E0x08000000")
    g.BackColor := "1B1B1B"
    g.MarginX := 0
    g.MarginY := 0
    g.OnEvent("ContextMenu", (*) => Ungroup(grp))
    x := 3
    if (grp.offset > 0) {
        b1 := g.Add("Text", "x" x " y4 w18 h18 Center cE0E0E0", "<")
        b1.OnEvent("Click", (*) => (grp.offset := Max(0, grp.offset - 1), grp.needRender := true))
        x += 20
    }
    i := 0
    while (i < vis && grp.offset + i < n) {
        idx := grp.offset + i + 1
        title := WinGetTitle(grp.members[idx])
        if (StrLen(title) > 16)
            title := SubStr(title, 1, 15) "…"
        color := (idx = grp.active) ? "4FC1FF" : "B4B4B4"
        tab := g.Add("Text", "x" x " y4 w" tabW " h18 Center c" color, title)
        tab.OnEvent("Click", ActivateMember.Bind(grp, idx))
        x += tabW + 2
        i++
    }
    if (grp.offset + vis < n) {
        b2 := g.Add("Text", "x" x " y4 w18 h18 Center cE0E0E0", ">")
        b2.OnEvent("Click", (*) => (grp.offset := grp.offset + 1, grp.needRender := true))
    }
    grp.gui := g
    g.Show("x" grp.cell.l " y" grp.cell.t " w" barW " h26 NA")
    grp.shown := true
}


ActivateMember(grp, idx, *) {
    global gGroupStyle
    if (idx > grp.members.Length)
        return
    if GetKeyState("Ctrl", "P") {
        ; ctrl+click a tab = take that window OUT of the group
        RemoveMember(grp, idx)
        return
    }
    prev := grp.active
    grp.active := idx
    if (gGroupStyle = "minimize" && prev != idx && prev >= 1 && prev <= grp.members.Length)
        WinMinimize(grp.members[prev])
    WinActivate(grp.members[idx])
    grp.needRender := true
}


RemoveMember(grp, idx) {
    global
    h := grp.members[idx]
    grp.members.RemoveAt(idx)
    if (grp.active >= idx)
        grp.active := Max(1, grp.active - 1)
    Log("group member removed: " h " (" grp.members.Length " left)")
    if (grp.members.Length < 2) {
        Ungroup(grp)
        return
    }
    grp.needRender := true
}


Ungroup(grp) {
    global
    for i, g in gGroups
        if (g = grp) {
            gGroups.RemoveAt(i)
            break
        }
    try grp.gui.Destroy()
    grp.gui := 0
    grp.shown := false
    ; Members hidden by the minimize style come back: dissolving a
    ; group must not strand windows minimized with no tab bar left.
    for m in grp.members {
        try if (WinGetMinMax(m) = -1)
            WinRestore(m)
    }
    Log("group ungrouped — windows stay where they are")
}


GroupCleanupExit(*) {
    global gGroups, gGroupStyle
    try {
        for grp in gGroups {
            try grp.gui.Destroy()
            if (gGroupStyle = "minimize") {
                for m in grp.members {
                    try if (WinGetMinMax(m) = -1)
                        WinRestore(m)
                }
            }
        }
    }
}


MaintainGroups() {
    global gGroups, gBarVisibility
    if (gGroups.Length = 0)
        return
    fg := WinExist("A")
    alive := []
    for grp in gGroups {
        live := []
        for m in grp.members
            if DllCall("IsWindow", "ptr", m)
                live.Push(m)
        grp.members := live
        ; Cluster members by rect: the stack is the largest cluster
        ; (ties: the one holding the speaker). A member outside it was
        ; dragged away alone and leaves the group; when the whole
        ; stack moved together (tidy/restore) the cluster IS the new
        ; rect and the bar follows it. Minimized members (minimize
        ; style) keep their place regardless of rect.
        clusters := []
        for idx2, m in grp.members {
            if (WinGetMinMax(m) = -1)
                continue
            rcM := VisibleRect(m)
            placedC := false
            for cl in clusters {
                if (Abs(rcM.left - cl.rect.left) <= 8 && Abs(rcM.top - cl.rect.top) <= 8
                    && Abs(rcM.right - cl.rect.right) <= 8 && Abs(rcM.bottom - cl.rect.bottom) <= 8) {
                    cl.members.Push(m)
                    if (idx2 = grp.active)
                        cl.hasActive := true
                    placedC := true
                    break
                }
            }
            if !placedC
                clusters.Push({rect: rcM, members: [m], hasActive: (idx2 = grp.active)})
        }
        if (clusters.Length) {
            main := clusters[1]
            for cl in clusters {
                if (cl.members.Length > main.members.Length
                    || (cl.members.Length = main.members.Length && cl.hasActive && !main.hasActive))
                    main := cl
            }
            kept := []
            newActive := 0
            for idx2, m in grp.members {
                keepM := (WinGetMinMax(m) = -1)
                if !keepM {
                    for mm in main.members {
                        if (mm = m) {
                            keepM := true
                            break
                        }
                    }
                }
                if keepM {
                    kept.Push(m)
                    if (idx2 = grp.active)
                        newActive := kept.Length
                } else {
                    Log("group member " m " moved out of the group cell; removed")
                }
            }
            grp.members := kept
            if (newActive >= 1)
                grp.active := newActive
            if (Abs(main.rect.left - grp.cell.l) > 4 || Abs(main.rect.top - grp.cell.t) > 4
                || Abs(main.rect.right - grp.cell.r) > 4 || Abs(main.rect.bottom - grp.cell.b) > 4) {
                grp.cell := {l: main.rect.left, t: main.rect.top, r: main.rect.right, b: main.rect.bottom}
                grp.needRender := true
            }
        }
        if (grp.members.Length < 2) {
            try grp.gui.Destroy()
            grp.gui := 0
            grp.shown := false
            Log("group dissolved (" grp.members.Length " member(s) left)")
            continue
        }
        if (grp.active > grp.members.Length)
            grp.active := grp.members.Length
        if (grp.needRender) {
            grp.needRender := false
            ; RenderBar shows the gui unconditionally and sets shown=true.
            ; The visibility logic below hides it again when the bar
            ; should be hidden — restoring the old flag here left a
            ; physically visible bar that no branch would ever hide.
            RenderBar(grp)
        }
        vis := true
        if (gBarVisibility = "foreground") {
            vis := false
            for m in grp.members
                if (m = fg)
                    vis := true
        }
        if (vis && !grp.shown) {
            grp.gui.Show("NA")
            grp.shown := true
        } else if (!vis && grp.shown) {
            grp.gui.Hide()
            grp.shown := false
        }
        alive.Push(grp)
    }
    gGroups := alive
}
