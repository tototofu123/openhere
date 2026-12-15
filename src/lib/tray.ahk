; OpenHere — tray module
; Part of the v1.0.0 module split. See src/OpenHere.ahk.

; ------------------------------------------------------------
; Tray
; ------------------------------------------------------------
BuildTray() {
    global
    EnsureRuntimeIcons()
    A_IconTip := "OpenHere — apps open where you are"

    A_TrayMenu.Delete()
    A_TrayMenu.Add("Enabled`t(what makes windows follow you)", MenuToggleEnabled)
    A_TrayMenu.Add("Snap into empty space", MenuToggleSnap)
    A_TrayMenu.Add("Run at startup", MenuToggleStartup)
    A_TrayMenu.Add()  ; separator
    A_TrayMenu.Add()
    A_TrayMenu.Add("Group windows`t" gGroupHotkey, (*) => GroupHotkey())
    A_TrayMenu.Add("Snap active window`t" gSnapHotkey, (*) => SnapActiveWindow())
    A_TrayMenu.Add("Tidy this monitor`t" gTidyHotkey, (*) => TidyNow())
    A_TrayMenu.Add("Fix active taskbar button`t" gTaskbarHotkey, (*) => RefreshActiveTaskbar())
    A_TrayMenu.Add("Edit rules...", MenuEditRules)
    A_TrayMenu.Add("Reload rules", MenuReloadRules)
    A_TrayMenu.Add()
    A_TrayMenu.Add("Quit", MenuQuit)
    ; Single left-click toggles via the default item. The property is
    ; ClickCount — ".Click := 1" silently sets an unused expando property
    ; and leaves ClickCount at 2 (verified against AHK itself).
    ; No OnMessage(0x404) handler on top of this: AHK fires the default
    ; item on WM_LBUTTONDOWN, and an UP handler would toggle twice.
    A_TrayMenu.ClickCount := 1
    A_TrayMenu.Default := "Enabled`t(what makes windows follow you)"
    RefreshTray()
}


RefreshTray() {
    global gEnabled, gPlacement, gRunAtStartup
    if gEnabled
        A_TrayMenu.Check("Enabled`t(what makes windows follow you)")
    else
        A_TrayMenu.Uncheck("Enabled`t(what makes windows follow you)")
    if (gPlacement = "snap")
        A_TrayMenu.Check("Snap into empty space")
    else
        A_TrayMenu.Uncheck("Snap into empty space")
    if gRunAtStartup
        A_TrayMenu.Check("Run at startup")
    else
        A_TrayMenu.Uncheck("Run at startup")
    UpdateTrayIcon()
    UpdateDesktopShortcutIcon()
}


; ---- tray icon: the logo; a left-click is the enable/disable toggle
TrayIconPath(on) {
    return LatestIcon(on ? "tray-on-" : "tray-off-")
}


; icons are hash-versioned by the generator — glob for the newest so the
; shell icon cache can never serve a stale render
LatestIcon(prefix) {
    best := ""
    bestTime := 0
    for dir in [A_ScriptDir "\assets\", A_ScriptDir "\..\assets\"]
    {
        Loop Files, dir prefix "*.ico"
        {
            if (A_LoopFileTimeModified > bestTime)
            {
                bestTime := A_LoopFileTimeModified
                best := A_LoopFileFullPath
            }
        }
    }
    return best
}


; The single-file download has no assets folder next to it, so the
; state-colored tray icon would silently fall back to the default
; AutoHotkey icon. Generate plain state icons (green on / red off,
; white inset so state is not color alone) on first run when the
; shipped assets are absent. Real assets always win when present.
WriteStateIcon(path, r, g, b) {
    size := 32
    header := 22, info := 40
    pixels := size * size * 4
    maskRow := ((size + 31) // 32) * 4
    mask := maskRow * size
    total := header + info + pixels + mask
    buf := Buffer(total, 0)
    NumPut("UShort", 1, buf, 2)                 ; ICONDIR type = icon
    NumPut("UShort", 1, buf, 4)                 ; count
    NumPut("UChar", size, buf, 6)               ; width
    NumPut("UChar", size, buf, 7)               ; height
    NumPut("UShort", 1, buf, 10)                ; planes (entry offset 10)
    NumPut("UShort", 32, buf, 12)               ; bit count
    NumPut("UInt", info + pixels + mask, buf, 14)
    NumPut("UInt", header, buf, 18)
    NumPut("UInt", info, buf, 22)               ; BITMAPINFOHEADER size
    NumPut("Int", size, buf, 26)                ; width
    NumPut("Int", size * 2, buf, 30)            ; height (XOR + AND)
    NumPut("UShort", 1, buf, 34)                ; planes
    NumPut("UShort", 32, buf, 36)               ; bit count
    off := header + info
    Loop size {
        y := A_Index - 1
        Loop size {
            x := A_Index - 1
            inset := (x < 6 || x >= size - 6 || y < 6 || y >= size - 6)
            cr := inset ? 255 : r, cg := inset ? 255 : g, cb := inset ? 255 : b
            NumPut("UChar", cb, buf, off)
            NumPut("UChar", cg, buf, off + 1)
            NumPut("UChar", cr, buf, off + 2)
            NumPut("UChar", 255, buf, off + 3)
            off += 4
        }
    }
    try {
        FileAppend(buf, path)   ; Buffer writes raw bytes (FileOpen "wb" rejected here)
        return true
    }
    return false
}


EnsureRuntimeIcons() {
    dir := A_ScriptDir "\assets"
    try DirCreate(dir)
    if (!LatestIcon("tray-on-") && WriteStateIcon(dir "\tray-on-runtime.ico", 0x35, 0xC7, 0x59))
        Log("runtime tray-on icon generated (no assets folder found)")
    if (!LatestIcon("tray-off-") && WriteStateIcon(dir "\tray-off-runtime.ico", 0xE0, 0x3C, 0x31))
        Log("runtime tray-off icon generated (no assets folder found)")
    if (!LatestIcon("desktop-on-") && WriteStateIcon(dir "\desktop-on-runtime.ico", 0x35, 0xC7, 0x59))
        Log("runtime desktop-on icon generated")
    if (!LatestIcon("desktop-off-") && WriteStateIcon(dir "\desktop-off-runtime.ico", 0xE0, 0x3C, 0x31))
        Log("runtime desktop-off icon generated")
}


UpdateTrayIcon() {
    global
    p := TrayIconPath(gEnabled)
    if (p != "")
        TraySetIcon(p)
    A_IconTip := gEnabled ? "OpenHere — ON (left-click to pause)" : "OpenHere — OFF (left-click to resume)"
}


MenuToggleSnap(*) {
    global
    gPlacement := (gPlacement = "snap") ? "center" : "snap"
    IniWrite(gPlacement, ConfigPath(), "general", "placement")
    RefreshTray()
    Log("toggled placement=" gPlacement)
}


MenuToggleEnabled(*) {
    global
    gEnabled := !gEnabled
    IniWrite(gEnabled ? "1" : "0", ConfigPath(), "general", "enabled")
    RefreshTray()
    Log("toggled enabled=" gEnabled)
}


MenuToggleStartup(*) {
    global gRunAtStartup
    SetRunAtStartup(!gRunAtStartup)
}


MenuEditRules(*) {
    path := ConfigPath()
    if !FileExist(path)
        WriteDefaultConfig(path)
    Run('notepad.exe "' path '"')
}


MenuReloadRules(*) {
    global gGroupHotkey, gSnapHotkey, gTidyHotkey, gEnabledHotkey, gTaskbarHotkey, gGroupNextHotkey, gGroupPrevHotkey, gRaiseHotkey, gLowerHotkey, gSwitcherHotkey
    ; Unregister the current chords first: editing a hotkey in the ini and
    ; reloading used to silently keep the old binding until restart.
    for hk in [gGroupHotkey, gSnapHotkey, gTidyHotkey, gEnabledHotkey, gTaskbarHotkey, gGroupNextHotkey, gGroupPrevHotkey, gRaiseHotkey, gLowerHotkey, gSwitcherHotkey] {
        if (hk != "")
            try Hotkey(hk, "Off")
    }
    LoadConfig()
    RegisterHotkeys()
    ApplyRunAtStartup()
    RefreshTray()
    Log("rules reloaded")
}


MenuQuit(*) {
    ExitApp
}



; ---- desktop shortcut: launcher with the state-colored logo.
; The .lnk's icon file is swapped green/red whenever the state flips
; (two separate files, so the shell icon cache never goes stale).

DesktopShortcutPath() {
    return A_Desktop "\OpenHere.lnk"
}


DesktopIconPath(on) {
    return LatestIcon(on ? "desktop-on-" : "desktop-off-")
}


EnsureDesktopShortcut() {
    global
    lnk := DesktopShortcutPath()
    try {
        existed := FileExist(lnk) ? true : false
        ws := ComObject("WScript.Shell")
        sc := ws.CreateShortcut(lnk)
        changed := false
        if (sc.TargetPath != A_AhkPath) {
            sc.TargetPath := A_AhkPath
            changed := true
        }
        wantArgs := '"' A_ScriptDir "\toggle.ahk" '"'
        if (sc.Arguments != wantArgs) {
            sc.Arguments := wantArgs
            changed := true
        }
        if (sc.WorkingDirectory != A_ScriptDir) {
            sc.WorkingDirectory := A_ScriptDir
            changed := true
        }
        icon := DesktopIconPath(gEnabled)
        if (icon != "" && !InStr(sc.IconLocation, icon)) {
            sc.IconLocation := icon
            changed := true
        }
        changed := true   ; always save — triggers a shell notification so
                          ; the desktop re-renders the icon after regeneration
        sc.Save()
        Log("desktop shortcut " (existed ? "updated" : "created") " (double-click = toggle)")
    } catch Error as err
        Log("desktop shortcut failed: " err.Message)
}


; the double-click helper: toggles the running OpenHere, starts it if
; it isn't running; OpenHere (re)writes it at startup with its own path
WriteToggleHelper() {
    global
    helper := A_ScriptDir "\toggle.ahk"
    q := Chr(34)   ; the quote character — no escaped-quote spaghetti
    lines := []
    lines.Push("#Requires AutoHotkey v2.0")
    lines.Push("#SingleInstance Off")
    lines.Push("DetectHiddenWindows true")
    lines.Push("if WinExist(" q A_ScriptName " ahk_class AutoHotkey" q ")")
    lines.Push("    PostMessage 0x404, 0, 0x202")
    lines.Push("else")
    lines.Push("    Run " q A_ScriptFullPath q)
    content := ""
    for sLine in lines
        content .= sLine "`n"
    f := FileOpen(helper, "w")
    f.Write(content)
    f.Close()
    Log("toggle helper written")
}


UpdateDesktopShortcutIcon() {
    global
    lnk := DesktopShortcutPath()
    if !FileExist(lnk)
        return
    icon := DesktopIconPath(gEnabled)
    if (icon = "")
        return
    try {
        ws := ComObject("WScript.Shell")
        sc := ws.CreateShortcut(lnk)
        if !InStr(sc.IconLocation, icon) {
            sc.IconLocation := icon
            sc.Save()
            Log("desktop shortcut icon -> " (gEnabled ? "green" : "red"))
        }
    } catch Error as err
        Log("desktop icon update failed: " err.Message)
}
