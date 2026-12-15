; OpenHere — switcher module
; Part of the v1.0.0 module split. See src/OpenHere.ahk.

; ------------------------------------------------------------
; Window switcher overlay (Ctrl+Alt+W by default): every manageable
; window grouped by monitor, arrow keys + Enter (or double-click)
; to focus. Text rows for now; the filter matches placement's view
; of the desktop (no shell, ghosts, cloaked, or other-desktop
; windows), so the list is exactly what OpenHere manages.
; ------------------------------------------------------------

SwitcherInclude(hwnd) {
    global SHELL_CLASSES, SHELL_PROCESSES
    if !DllCall("IsWindowVisible", "ptr", hwnd, "int")
        return false
    if DllCall("GetAncestor", "ptr", hwnd, "uint", GA_ROOT, "ptr") != hwnd
        return false
    if DllCall("GetWindow", "ptr", hwnd, "uint", GW_OWNER, "ptr")
        return false
    exStyle := DllCall("GetWindowLongPtrW", "ptr", hwnd, "int", GWL_EXSTYLE, "ptr")
    if (exStyle & WS_EX_TOOLWINDOW) || (exStyle & WS_EX_NOACTIVATE)
        return false
    cloaked := 0
    DllCall("dwmapi\DwmGetWindowAttribute", "ptr", hwnd, "uint", DWMWA_CLOAKED,
            "uint*", &cloaked, "uint", 4, "int")
    if (cloaked != 0)
        return false
    if (WindowOnCurrentDesktop(hwnd) = 0)
        return false
    cls := WinGetClass(hwnd)
    if (cls = "Progman" || cls = "WorkerW" || cls = "Shell_TrayWnd" || cls = "Shell_SecondaryTrayWnd")
        return false
    for ignore in SHELL_CLASSES
        if (StrCompare(cls, ignore, false) = 0)
            return false
    if (SubStr(cls, 1, 13) = "Microsoft.UI." || SubStr(cls, 1, 11) = "Windows.UI.")
        return false
    proc := StrLower(WinGetProcessName(hwnd))
    for ignore in SHELL_PROCESSES
        if (proc = ignore)
            return false
    if (proc = StrLower(A_ScriptName))
        return false
    return true
}


; Rows grouped by monitor index (z-order preserved within a monitor,
; which is WinGetList's order): {hwnd, title, mon, proc}.
BuildSwitcherRows() {
    byMon := Map()
    for h in WinGetList() {
        try {
            if !SwitcherInclude(h)
                continue
            idx := MonitorIndexFromHandle(MonitorFromHwnd(h))
            title := WinGetTitle(h)
            if (title = "")
                title := "(untitled)"
            row := {hwnd: h, title: title, mon: idx, proc: WinGetProcessName(h)}
            if !byMon.Has(idx)
                byMon[idx] := []
            byMon[idx].Push(row)
        }
    }
    rows := []
    keys := []
    for idx in byMon
        keys.Push(idx)
    ; insertion sort (monitor counts are tiny)
    Loop keys.Length {
        i := A_Index
        while (i > 1 && keys[i - 1] > keys[i]) {
            tmp := keys[i - 1]
            keys[i - 1] := keys[i]
            keys[i] := tmp
            i -= 1
        }
    }
    for idx in keys
        for row in byMon[idx]
            rows.Push(row)
    return rows
}


ShowWindowSwitcher(*) {
    global gSwitcherGui, gSwitcherLv, gSwitcherRows
    CloseSwitcher()
    gSwitcherRows := BuildSwitcherRows()

    g := Gui("+Resize", "OpenHere — windows")
    gSwitcherGui := g
    g.OnEvent("Close", (*) => CloseSwitcher())
    try g.OnEvent("Escape", (*) => CloseSwitcher())
    lv := g.Add("ListView", "w760 h420", ["Window", "Monitor", "Process"])
    gSwitcherLv := lv
    for row in gSwitcherRows
        lv.Add(, row.title, "Monitor " row.mon, row.proc)
    lv.OnEvent("DoubleClick", SwitcherActivateRow)
    ; Arrow keys are native to the ListView; Enter activates via a
    ; temporary global hotkey (removed on every close path).
    try Hotkey("Enter", SwitcherEnter, "On")
    g.Show("w780 h460 Center")
    try lv.Focus()
    if (lv.GetCount() > 0)
        lv.Modify(1, "Select Focus")
}


SwitcherEnter(*) {
    global gSwitcherGui, gSwitcherLv
    if (!gSwitcherGui || !gSwitcherLv) {
        try Hotkey("Enter", "Off")
        return
    }
    SwitcherActivateRow(gSwitcherLv, gSwitcherLv.GetNext(0))
}


SwitcherActivateRow(lv, row) {
    global gSwitcherRows
    if (!row || row < 1 || row > gSwitcherRows.Length)
        return
    hwnd := gSwitcherRows[row].hwnd
    CloseSwitcher()
    if DllCall("IsWindow", "ptr", hwnd)
        try WinActivate(hwnd)
}


CloseSwitcher() {
    global gSwitcherGui, gSwitcherLv, gSwitcherRows
    try Hotkey("Enter", "Off")
    if (gSwitcherGui) {
        try gSwitcherGui.Destroy()
        gSwitcherGui := 0
        gSwitcherLv := 0
        gSwitcherRows := []
    }
}
