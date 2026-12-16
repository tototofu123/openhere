#Requires AutoHotkey v2.0
#SingleInstance Force

; ============================================================
;  OpenHere — apps open where you are
;  A free, portable, single-exe tray utility that moves every
;  newly opened window to the monitor your mouse cursor is on.
;  Idea 032 · https://github.com/tototofu123/openhere
; ============================================================
;  How it works, in one breath:
;  Windows tells us when a new top-level window shows up.
;  We check it is a real app window (not a cloaked ghost, not
;  the shell, not an owned dialog), look where your cursor is,
;  and quietly SetWindowPos it to that monitor's work area —
;  preserving maximized state and re-asserting briefly against
;  apps that restore their own saved geometry.
; ============================================================

; ---- Per-monitor DPI awareness: without this Windows lies
; ---- about coordinates on mixed-DPI monitor setups.
DllCall("SetThreadDpiAwarenessContext", "ptr", -4, "ptr")

; ---- constants
EVENT_OBJECT_SHOW   := 0x8002
WINEVENT_OUTOFCONTEXT := 0x0000
WINEVENT_SKIPOWNPROCESS := 0x0002
MONITOR_DEFAULTTONEAREST := 2
DWMWA_CLOAKED := 14
DWMWA_EXTENDED_FRAME_BOUNDS := 9
DWMWA_WINDOW_CORNER_PREFERENCE := 33
DWMWCP_DEFAULT := 0
DWMWCP_DONOTROUND := 1
GA_ROOT := 2
GW_OWNER := 4
GWL_EXSTYLE := -20
WS_CAPTION := 0x00C00000
WS_EX_TOOLWINDOW := 0x00000080
WS_EX_NOACTIVATE := 0x08000000
SWP_NOZORDER := 0x0004
SWP_NOSIZE := 0x0001
SWP_NOMOVE := 0x0002
SWP_FRAMECHANGED := 0x0020
SWP_NOACTIVATE := 0x0010
SWP_NOOWNERZORDER := 0x0200
SW_MAXIMIZE := 3

; ---- autostart lives in the per-user Run key, not a Startup .lnk:
; a .lnk pointing at a bare .ahk silently stops working if the AutoHotkey
; file association is ever changed or AHK is reinstalled somewhere else.
RUN_KEY := "HKCU\Software\Microsoft\Windows\CurrentVersion\Run"
RUN_NAME := "OpenHere"

; ---- crowded-viewport rules
MAX_WINDOWS := 9        ; beyond this, fall back to the overlapping mechanism
BROWSER_PROCS := ["chrome.exe", "msedge.exe", "firefox.exe", "opera.exe",
                  "brave.exe", "vivaldi.exe", "iron.exe", "chromium.exe"]

; ---- windows that ARE the shell (taskbar, start, search,
; ---- action center, IME). Never managed, never moved.
SHELL_CLASSES := [
    "Shell_TrayWnd", "Shell_SecondaryTrayWnd", "Progman", "WorkerW",
    "SysListView32", "TaskListThumbnailWnd", "NotifyIconOverflowWindow",
    "TopLevelWindowForOverflowXamlIsland", "XamlExplorerHostIslandWindow",
    "Windows.UI.Core.CoreWindow", "Windows.UI.Composition.DesktopWindowContentBridge"
]
SHELL_PROCESSES := [
    "searchhost.exe", "startmenuexperiencehost.exe", "shellexperiencehost.exe",
    "shellhost.exe", "applicationframehost.exe", "runtimebroker.exe",
    "textinputhost.exe", "widgets.exe", "msedgewebview2.exe"
]

; ---- state
gSeen := Map()          ; hwnd -> true (already handled)
gWarmupSeen := Map()    ; hwnd -> {pid} for windows that existed at startup (never auto-placed)
gTransientCycles := Map() ; hwnd -> birth-state retry cycles exhausted (seen-release cap)
gLastActive := Map()    ; hwnd -> tick of last time it was foreground
gSplitAt := Map()       ; hwnd -> tick when it was last split (avoid splitting twice)
gPlaceAt := Map()       ; hwnd -> tick of last placement (hook cooldown)
gPlaced := Map()        ; hwnd -> {pid, mon, desired} for windows we already placed
gMaxState := Map()      ; hwnd -> {mm, full, mon, desired} for windows we placed
gRestoreGuard := Map()  ; hwnd -> tick when OpenHere itself restored the window
gUserShape := Map()     ; hwnd -> last shape seen while the mouse button was down

; ---- agent-launched windows (issue #1)
gAgentQuiet := true
gAgentQuietProcs := Map()   ; per-process quiet overrides from agent commands
gAgentProcs := []
gAgentCmdFile := ""
gRules := Map()         ; "notepad.exe" -> "cursor" | "never" | "monitor:N"
gEnabled := true
gPlacement := "center"
gMonitorModes := Map()  ; monitor index -> snap|center|never ([monitors] presets)
gRunAtStartup := true
gDebug := false
gLogPath := ""
gHookCallback := 0      ; keep referenced or the hook dies
gVDManager := 0         ; IVirtualDesktopManager COM ptr (0 = unavailable)
gVDChecked := false     ; virtual-desktop COM creation attempted
gVDInternal := 0        ; IVirtualDesktopManagerInternal COM ptr (0 = unavailable)
gVDAppViews := 0        ; IApplicationViewCollection COM ptr
gVDInternalChecked := false
gEnumWindows := []      ; scratch buffer for Win32AllWindows enumeration
gDestroyCallback := 0   ; same for the destroy hook
gPending := []          ; deferred re-checks / re-asserts (watchdog queue)

; ---- live drag tracking (issues #2 and #3)
gDragHwnd := 0
gDragRect := 0
gDragHist := []         ; recent cursor samples during a drag {x, y, t}
gDragStartX := 0
gDragStartY := 0
gDragDwellMs := 400     ; ms stopped mid-drag before the target goes fine (1/6)
gDragFastSpeed := 2500  ; px/s flick toward an edge that signals the fine half
gDragActive := false
gDragCell := 0
gDragMon := 0
gDragStartMon := 0
gDragOverlay := 0
gDragLastCellKey := ""
gDragSplitHwnd := 0       ; occupant to halve when dropping on a taken cell
gDragSplitRect := 0       ; the half that occupant keeps

; ---- grouping (idea: like agent-bus rooms — a name, members, one speaker)
gGroups := []           ; live groups: {members, active, cell, gui, shown, offset, needRender}
gGroupMode := false     ; grouping mode on = click windows to select
gGroupEditGrp := 0      ; group being edited in group mode (0 = creating a new group)
gBarDragGrp := 0        ; group whose tab is being drag-reordered
gBarDragIdx := 0
gBarDragX := 0
gGroupSel := []         ; selection order
gGroupOverlays := Map() ; hwnd -> highlight gui
gGroupBanner := 0
gGroupHotkey := "^!g"
gGroupNextHotkey := "^!Right"
gGroupPrevHotkey := "^!Left"
gRaiseHotkey := "^!Up"
gLowerHotkey := "^!Down"
gSwitcherHotkey := "^!w"
gSwitcherGui := 0
gSwitcherLv := 0
gSwitcherRows := []
gEnabledHotkey := "^!o"
gActivateOnMove := true
gMediaProcs := Map()
gSnapHotkey := "^!s"
gTidyHotkey := "^!t"
gTaskbarHotkey := "^!b"
gGroupStyle := "overlap" 
gHookHandle := 0


; ---- begin lib\config.ahk ----
; OpenHere — config module
; Part of the v1.0.0 module split. See src/OpenHere.ahk.

; ------------------------------------------------------------
; Config
; ------------------------------------------------------------
ConfigPath() {
    return A_ScriptDir "\openhere.ini"
}


WriteDefaultConfig(path) {
    ; one line per element — a bare continuation block in FileAppend() writes
    ; only a BOM on some v2 builds, which leaves a fresh install with a broken ini
    lines := ["[general]",
    "; master switch, mirrored by the tray icon checkbox",
    "enabled=1",
    "; placement: snap   = fill the next free slot on the monitor",
    ";                    (half -> other half, third -> middle third,",
    ";                     quarter -> next quarter, half+quarter -> last quarter)",
    ";            center = always center new windows (v0.1 behavior)",
    "placement=snap",
    "; activate a window after moving it across monitors so its taskbar",
    "; button follows (newly launched apps also come to the front)",
    "activate_on_move=1",
    "; launch automatically at Windows startup (per-user registry Run key)",
    "run_at_startup=1",
    "",
    "[debug]",
    "; set to 1 to write a log of every decision next to this file",
    "log=0",
    "",
    "[grouping]",
    "; hotkeys (AHK syntax): ^ = Ctrl, ! = Alt, + = Shift",
    "; group mode: press once, click windows, press again to confirm",
    "hotkey=^!g",
    "; snap the active window into the next free slot",
    "snap_hotkey=^!s",
    "; tidy all windows on the cursor's monitor",
    "tidy_hotkey=^!t",
    "; refresh the active window's taskbar button",
    "taskbar_hotkey=^!b",
    "; enable/disable the whole app",
    "enabled_hotkey=^!o",
    "; cycle the speaker within the foreground window's group",
    "group_next_hotkey=^!Right",
    "group_prev_hotkey=^!Left",
    "; raise/lower the active window one step in the z-order",
    "raise_hotkey=^!Up",
    "lower_hotkey=^!Down",
    "; window switcher overlay (all monitors, grouped by monitor)",
    "switcher_hotkey=^!w",
    "; group tab bar: always = visible while the group exists (recommended)",
    ";                foreground = only while a member is the active window",
    "bar_visibility=always",
    "",
    "[agent]",
    "; windows launched by a coding agent (Playwright browsers, test terminals)",
    "; are placed out of the way and put behind the active window",
    "quiet=1",
    "; ancestor process names that identify an agent's child processes",
    "procs=opencode.exe,perihel.exe,codex.exe,claude.exe,node.exe,python.exe,python3.exe,aider.exe",
    "; agent commands file (openhere.agent.cmd), one per line:",
    ";   quiet on|off | quiet proc:<name> on|off",
    ";   top|bottom|below|above|focus|snap <match> | group <match>...",
    ";   <match>: proc:<name.exe> | pid:<n> | title substring",
    "",
    "[selfmanaging]",
    "; apps that arrange their own window (Task Manager, Performance",
    "; Monitor) are placed once but never held or tidied: OpenHere and",
    "; the app would keep correcting each other",
    "processes=taskmgr.exe,perfmon.exe,resmon.exe,procmon.exe,procexp.exe",
    "",
    "[spawns]",
    "; apps that open a new window from the running instance (Windows",
    "; Terminal does). Their new window stays with the app instead of",
    "; following the cursor, so the app's windows do not scatter over",
    "; the screens",
    "processes=windowsterminal.exe,wt.exe",
    "",
    "[dragging]",
    "; while dragging, holding the cursor still for this long (ms)",
    "; switches the drop target to the fine half-slot (1/6 on a",
    "; portrait screen, 1/4 on a landscape one). Moving at all — a",
    "; direct drag — always takes the whole band (1/3 / 1/2).",
    "dwell_ms=400",
    "; flicking toward a screen edge faster than this (px/s) also",
    "; takes the fine half on that side, with no stop needed",
    "fast_speed=2500",
    "",
    "[media]",
    "; extra process names treated as media players (comma-separated):",
    "; a monitor where one covers 70%+ is protected from new windows",
    "; (fullscreen coverage protects any monitor regardless)",
    "processes=",
    "",
    "[monitors]",
    "; per-monitor placement presets (1-based, Windows display order):",
    ";   snap = tile into slots | center = center only | never = leave alone",
    "; monitors without a preset use [general] placement",
    "; 2=center",
    "",
    "[rules]",
    "; per-app rules win over the global behavior.",
    ";   never        = this app keeps Windows' own placement memory",
    ";   cursor       = follow the cursor (the default anyway)",
    ";   monitor:N    = pin this app to monitor N (1-based, as in",
    ";                  Windows display settings)",
    "; vlc.exe=never",
    "; obs64.exe=monitor:2"
    ]
    text := ""
    for line in lines
        text .= line "`n"
    FileAppend(text, path, "UTF-8")
}


; IniRead's default only applies when the key is ABSENT. A present-but-empty
; value (hotkey=) comes back as "" and then breaks Hotkey registration with
; a misleading log. Treat "" as unset and fall back to the default.
IniReadOr(path, section, key, def) {
    v := IniRead(path, section, key, def)
    return (v = "") ? def : v
}


LoadConfig() {
    global
    path := ConfigPath()
    if !FileExist(path) {
        ; A read-only install folder must not abort startup before the
        ; tray/hooks exist. Fall back to in-memory defaults.
        try WriteDefaultConfig(path)
        catch Error as err
            OutputDebug("OpenHere: cannot write default config: " err.Message "`n")
    }

    gEnabled := IniReadOr(path, "general", "enabled", "1") = "1"
    gPlacement := IniReadOr(path, "general", "placement", "snap")
    gMonitorModes := Map()
    Loop 8 {
        mv := StrLower(Trim(IniReadOr(path, "monitors", String(A_Index), "")))
        if (mv = "snap" || mv = "center" || mv = "never")
            gMonitorModes[A_Index] := mv
    }
    gDebug := IniReadOr(path, "debug", "log", "0") = "1"
    gLogPath := A_ScriptDir "\openhere.log"
    gGroupHotkey := IniReadOr(path, "grouping", "hotkey", "^!g")
    gGroupNextHotkey := IniReadOr(path, "grouping", "group_next_hotkey", "^!Right")
    gGroupPrevHotkey := IniReadOr(path, "grouping", "group_prev_hotkey", "^!Left")
    gEnabledHotkey := IniReadOr(path, "grouping", "enabled_hotkey", "^!o")
    gMediaProcs := Map()
    for mp in StrSplit(IniRead(path, "media", "processes", ""), ",", " \t") {
        mp := StrLower(Trim(mp))
        if (mp != "")
            gMediaProcs[mp] := true
    }
    for mp in ["vlc.exe", "mpv.exe", "potplayermini64.exe", "potplayermini.exe",
               "wmplayer.exe", "mpc-hc64.exe", "mpc-hc.exe", "spotify.exe", "itunes.exe"]
        gMediaProcs[mp] := true
    gSnapHotkey := IniReadOr(path, "grouping", "snap_hotkey", "^!s")
    gTidyHotkey := IniReadOr(path, "grouping", "tidy_hotkey", "^!t")
    gTaskbarHotkey := IniReadOr(path, "grouping", "taskbar_hotkey", "^!b")
    gGroupStyle := IniReadOr(path, "grouping", "mode", "overlap")
    gBarVisibility := IniReadOr(path, "grouping", "bar_visibility", "always")
    gActivateOnMove := IniReadOr(path, "general", "activate_on_move", "1") = "1"
    gRunAtStartup := IniReadOr(path, "general", "run_at_startup", "1") = "1"
    gAgentQuiet := IniReadOr(path, "agent", "quiet", "1") = "1"
    gAgentQuietProcs := Map()   ; per-process quiet overrides (agent commands)
    gRaiseHotkey := IniReadOr(path, "grouping", "raise_hotkey", "^!Up")
    gLowerHotkey := IniReadOr(path, "grouping", "lower_hotkey", "^!Down")
    gSwitcherHotkey := IniReadOr(path, "grouping", "switcher_hotkey", "^!w")
    try gDragDwellMs := Max(50, Min(1500, Integer(IniReadOr(path, "dragging", "dwell_ms", "400"))))
    catch
        gDragDwellMs := 400
    try gDragFastSpeed := Max(800, Min(6000, Integer(IniReadOr(path, "dragging", "fast_speed", "2500"))))
    catch
        gDragFastSpeed := 2500
    gAgentProcs := []
    for p in StrSplit(IniRead(path, "agent", "procs", ""), ",", " \t") {
        p := StrLower(Trim(p))
        if p != ""
            gAgentProcs.Push(p)
    }
    if gAgentProcs.Length = 0
        gAgentProcs := ["opencode.exe", "perihel.exe", "codex.exe", "claude.exe",
                        "node.exe", "python.exe", "python3.exe", "aider.exe"]
    gAgentCmdFile := A_ScriptDir "\openhere.agent.cmd"

    ; Apps that resize themselves: placed once, then left alone.
    gSelfManageProcs := Map()
    for mp in StrSplit(IniRead(path, "selfmanaging", "processes", ""), ",", " \t") {
        mp := StrLower(Trim(mp))
        if (mp != "")
            gSelfManageProcs[mp] := true
    }
    if (gSelfManageProcs.Count = 0) {
        for mp in ["taskmgr.exe", "perfmon.exe", "resmon.exe", "procmon.exe", "procexp.exe"]
            gSelfManageProcs[mp] := true
    }

    ; Apps that open a new window from the running instance.
    gSpawnProcs := Map()
    for mp in StrSplit(IniRead(path, "spawns", "processes", ""), ",", " \t") {
        mp := StrLower(Trim(mp))
        if (mp != "")
            gSpawnProcs[mp] := true
    }
    if (gSpawnProcs.Count = 0) {
        for mp in ["windowsterminal.exe", "wt.exe"]
            gSpawnProcs[mp] := true
    }

    gRules := Map()
    ; parse [rules] from the file directly: IniRead cannot return a
    ; whole section in v2, and per-app rules are the escape hatch
    inRules := false
    if FileExist(path) {
    Loop Read, path {
        line := Trim(A_LoopReadLine)
        if (line = "")
            continue
        if (SubStr(line, 1, 1) = "[") {
            inRules := (StrLower(line) = "[rules]")
            continue
        }
        if !inRules || SubStr(line, 1, 1) = ";"
            continue
        eq := InStr(line, "=")
        if !eq
            continue
        name := StrLower(Trim(SubStr(line, 1, eq - 1)))
        rule := Trim(SubStr(line, eq + 1))
        if (name != "")
            gRules[name] := rule
    }
    }
    if gDebug
        Log("config loaded: enabled=" gEnabled " rules=" gRules.Count)
}


Log(text) {
    global gDebug, gLogPath
    if !gDebug
        return
    ; UTF-8 on purpose: the default code page mangles the em dashes in the
    ; messages into "?X" and makes the log hard to read.
    try FileAppend(A_Now "  " text "`n", gLogPath, "UTF-8")
}


; ------------------------------------------------------------
; App lists
; ------------------------------------------------------------
; Apps that arrange their own window (Task Manager, Performance
; Monitor). They are placed once and then left alone: holding or
; tidying them means OpenHere and the app keep correcting each other,
; which is the "it keeps on tidying" the user reports.
IsSelfManagingProc(proc) {
    global gSelfManageProcs
    return gSelfManageProcs.Has(StrLower(proc))
}


; Apps that open a new window from the running instance (Windows
; Terminal does). Their new window stays with the app.
IsSpawnAppProc(proc) {
    global gSpawnProcs
    return gSpawnProcs.Has(StrLower(proc))
}


; ------------------------------------------------------------
; Autostart — per-user Run key. Rewritten on every launch, so moving
; the folder or reinstalling AutoHotkey repairs the entry by itself.
; The old Startup-folder .lnk is removed once and never recreated
; (a .lnk aimed at a bare .ahk depends on a file association).
; ------------------------------------------------------------
StartupCommand() {
    if A_IsCompiled
        return '"' A_ScriptFullPath '"'
    return '"' A_AhkPath '" "' A_ScriptFullPath '"'
}


ApplyRunAtStartup() {
    global gRunAtStartup, RUN_KEY, RUN_NAME
    legacy := A_Startup "\OpenHere.lnk"
    if FileExist(legacy)
        try FileDelete(legacy)
    if gRunAtStartup
        RegWrite(StartupCommand(), "REG_SZ", RUN_KEY, RUN_NAME)
    else
        RegDelete(RUN_KEY, RUN_NAME)
}


SetRunAtStartup(enabled) {
    global gRunAtStartup
    gRunAtStartup := enabled
    IniWrite(enabled ? "1" : "0", ConfigPath(), "general", "run_at_startup")
    ApplyRunAtStartup()
    RefreshTray()
    Log("run at startup " (enabled ? "enabled" : "disabled"))
}
; ---- end lib\config.ahk ----
; ---- begin lib\win32.ahk ----
; OpenHere — win32 module
; Part of the v1.0.0 module split. See src/OpenHere.ahk.

; ------------------------------------------------------------
; Win32 helpers (physical pixels, thanks to PMv2 context)
; ------------------------------------------------------------
MonitorWorkArea(hMon) {
    buf := Buffer(40, 0)
    NumPut("UInt", 40, buf, 0)
    if !DllCall("GetMonitorInfoW", "ptr", hMon, "ptr", buf, "ptr")
        return {left: 0, top: 0, right: 0, bottom: 0}
    return {
        left:   NumGet(buf, 20, "Int"),
        top:    NumGet(buf, 24, "Int"),
        right:  NumGet(buf, 28, "Int"),
        bottom: NumGet(buf, 32, "Int")
    }
}


CursorPoint() {
    pt := Buffer(8, 0)
    DllCall("GetCursorPos", "ptr", pt, "int")
    return {x: NumGet(pt, 0, "Int"), y: NumGet(pt, 4, "Int")}
}


MonitorFromPointPacked(x, y) {
    packed := (y << 32) | (x & 0xFFFFFFFF)
    return DllCall("MonitorFromPoint", "int64", packed, "uint", MONITOR_DEFAULTTONEAREST, "ptr")
}


MonitorFromHwnd(hwnd) {
    return DllCall("MonitorFromWindow", "ptr", hwnd, "uint", MONITOR_DEFAULTTONEAREST, "ptr")
}


; enumerate monitors (1-based, in Windows display-settings order)
MonitorList() {
    mons := []
    cb := CallbackCreate((hMon, hdc, pRect, data) => (mons.Push(hMon), true))
    DllCall("EnumDisplayMonitors", "ptr", 0, "ptr", 0, "ptr", cb, "ptr", 0)
    CallbackFree(cb)
    return mons
}


; The main screen: the one that carries the primary taskbar. It is
; found at runtime, so the app behaves the same on any machine — the
; primary screen is not "the horizontal one" or "monitor 1", it is
; whatever Windows says it is.
PrimaryMonitor() {
    taskbar := DllCall("FindWindow", "str", "Shell_TrayWnd", "str", "", "ptr")
    if taskbar
        return MonitorFromHwnd(taskbar)
    mons := MonitorList()
    return mons.Length ? mons[1] : 0
}


WindowPid(hwnd) {
    pid := 0
    DllCall("GetWindowThreadProcessId", "ptr", hwnd, "uint*", &pid, "uint")
    return pid
}


WindowRect(hwnd) {
    rc := Buffer(16, 0)
    DllCall("GetWindowRect", "ptr", hwnd, "ptr", rc, "int")
    return {
        left:   NumGet(rc, 0, "Int"),
        top:    NumGet(rc, 4, "Int"),
        right:  NumGet(rc, 8, "Int"),
        bottom: NumGet(rc, 12, "Int")
    }
}


; The window rect includes Windows' invisible resize borders, so two
; windows placed at adjacent cell edges visibly stop short of each other.
; DWM's extended frame bounds are the rectangle you actually SEE — use
; that for all placement decisions. Fall back to WindowRect when DWM has
; no usable answer (minimized/island windows report nonsense bounds).
VisibleRect(hwnd) {
    win := WindowRect(hwnd)
    fb := Buffer(16, 0)
    if DllCall("dwmapi\DwmGetWindowAttribute", "ptr", hwnd, "uint",
               DWMWA_EXTENDED_FRAME_BOUNDS, "ptr", fb, "uint", 16, "int") != 0
        return win
    vis := {left: NumGet(fb, 0, "Int"), top: NumGet(fb, 4, "Int"),
            right: NumGet(fb, 8, "Int"), bottom: NumGet(fb, 12, "Int")}
    if (vis.right <= vis.left || vis.bottom <= vis.top
        || Abs(vis.left - win.left) > 100 || Abs(vis.top - win.top) > 100
        || Abs(vis.right - win.right) > 100 || Abs(vis.bottom - win.bottom) > 100)
        return win
    return vis
}


; Windows 11 rounds floating windows but keeps snapped/maximized ones
; square. A SetWindowPos-placed window is still "floating" to DWM, so
; tiled windows would show rounded inner corners (unlike native snap).
; Mirror native snap by asking DWM not to round a window we tile.
SetWindowCorners(hwnd, square) {
    pref := square ? DWMWCP_DONOTROUND : DWMWCP_DEFAULT
    DllCall("dwmapi\DwmSetWindowAttribute", "ptr", hwnd, "uint",
            DWMWA_WINDOW_CORNER_PREFERENCE, "int*", &pref, "uint", 4, "int")
}


SetWindowPosRect(hwnd, x, y, w, h, square := true) {
    ; (x,y,w,h) is the VISIBLE frame we want. Expand it by each app's
    ; invisible border so the visible edges land flush on the cell —
    ; otherwise adjacent tiles leave a thin gap of wallpaper between.
    win := WindowRect(hwnd)
    vis := VisibleRect(hwnd)
    winW := win.right - win.left, winH := win.bottom - win.top
    visW := vis.right - vis.left, visH := vis.bottom - vis.top
    if (winW > 0 && winH > 0 && visW > 0 && visH > 0) {
        x -= vis.left - win.left
        y -= vis.top - win.top
        w += winW - visW
        h += winH - visH
    }
    DllCall("SetWindowPos", "ptr", hwnd, "ptr", 0, "int", x, "int", y,
            "int", w, "int", h, "uint", SWP_NOZORDER | SWP_NOACTIVATE | SWP_NOOWNERZORDER, "int")
    SetWindowCorners(hwnd, square)
}


Hex(v) => Format("0x{:X}", v)


; All top-level windows, INCLUDING cloaked ones on other virtual
; desktops. WinGetList() silently excludes cloaked windows, which
; made agent matching blind to parked windows (verified: a window
; moved to another desktop disappears from WinGetList but not from
; EnumWindows, and IsWindowVisible still reports true for it).
EnumCollectAppend(hwnd, lParam) {
    global gEnumWindows
    gEnumWindows.Push(hwnd)
    return true
}


Win32AllWindows() {
    global gEnumWindows
    gEnumWindows := []
    cb := CallbackCreate(EnumCollectAppend, "Fast")
    DllCall("EnumWindows", "ptr", cb, "ptr", 0)
    CallbackFree(cb)
    result := gEnumWindows
    gEnumWindows := []
    return result
}


; ------------------------------------------------------------
; Virtual desktops via the public IVirtualDesktopManager COM class.
; Fail-soft: every entry point degrades to "unknown" (-1 / "") when
; the class cannot be created, leaving callers on the cloaking-based
; fallback. The manager is created once and kept for the process
; lifetime (no CoInitialize/CoUninitialize of our own: AHK's runtime
; already initialized COM, and CoCreateInstance works regardless).
; ------------------------------------------------------------
VirtualDesktopManager() {
    global gVDManager, gVDChecked
    if (gVDChecked)
        return gVDManager
    gVDChecked := true
    gVDManager := 0
    clsid := Buffer(16, 0), iid := Buffer(16, 0), ppv := Buffer(8, 0)
    DllCall("ole32\CLSIDFromString", "wstr", "{aa509086-5ca9-4c25-8f95-589d3c07b48a}", "ptr", clsid)
    DllCall("ole32\CLSIDFromString", "wstr", "{a5cd92ff-29be-454c-8d04-d82879fb3f1b}", "ptr", iid)
    hr := DllCall("ole32\CoCreateInstance", "ptr", clsid, "ptr", 0, "uint", 1, "ptr", iid, "ptr", ppv, "int")
    if (hr = 0)
        gVDManager := NumGet(ppv, 0, "ptr")
    return gVDManager
}


; 1 = on the current virtual desktop, 0 = on another one, -1 = unknown
WindowOnCurrentDesktop(hwnd) {
    mgr := VirtualDesktopManager()
    if !mgr
        return -1
    vtbl := NumGet(mgr, 0, "ptr")
    fn := NumGet(vtbl, 3 * 8, "ptr")   ; IsWindowOnCurrentVirtualDesktop
    outVal := 0
    hr := DllCall(fn, "ptr", mgr, "ptr", hwnd, "int*", &outVal, "int")
    if (hr != 0)
        return -1
    return outVal ? 1 : 0
}


; GUID string of the desktop hosting hwnd ("" when unknown).
WindowDesktopId(hwnd) {
    mgr := VirtualDesktopManager()
    if !mgr
        return ""
    vtbl := NumGet(mgr, 0, "ptr")
    fn := NumGet(vtbl, 4 * 8, "ptr")   ; GetWindowDesktopId
    guid := Buffer(16, 0)
    hr := DllCall(fn, "ptr", mgr, "ptr", hwnd, "ptr", guid, "int")
    if (hr != 0)
        return ""
    strBuf := Buffer(8, 0)
    if (DllCall("ole32\StringFromCLSID", "ptr", guid, "ptr", strBuf, "int") != 0)
        return ""
    p := NumGet(strBuf, 0, "ptr")
    s := p ? StrGet(p, "UTF-16") : ""
    if p
        DllCall("ole32\CoTaskMemFree", "ptr", p)
    return s
}


; ------------------------------------------------------------
; Internal virtual-desktop API (undocumented ImmersiveShell COM).
; The public manager above can neither enumerate desktops nor move
; another process's window; the internal interface can do both
; WITHOUT switching the visible desktop. IIDs and vtable slots are
; build-specific: the set below is the Windows 11 24H2/25H2/26H2
; family (builds 26100-26999), verified live on 26200 and 26300.
; Outside that range everything here fail-softs to 0/false, exactly
; like the public-API helpers.
; ------------------------------------------------------------
VDInternalBuildOk() {
    build := 0
    try build := Integer(RegRead("HKLM\SOFTWARE\Microsoft\Windows NT\CurrentVersion", "CurrentBuildNumber"))
    return (build >= 26100 && build < 27000)
}


VDGuidBuffer(guidStr) {
    buf := Buffer(16, 0)
    DllCall("ole32\CLSIDFromString", "wstr", guidStr, "ptr", buf)
    return buf
}


VDGuidToString(guidBuf) {
    strBuf := Buffer(8, 0)
    if (DllCall("ole32\StringFromCLSID", "ptr", guidBuf, "ptr", strBuf, "int") != 0)
        return ""
    p := NumGet(strBuf, 0, "ptr")
    s := p ? StrGet(p, "UTF-16") : ""
    if p
        DllCall("ole32\CoTaskMemFree", "ptr", p)
    return s
}


VDQueryService(shell, sidStr, iidStr) {
    sid := VDGuidBuffer(sidStr), iid := VDGuidBuffer(iidStr), ppv := Buffer(8, 0)
    vtbl := NumGet(shell, 0, "ptr")
    fn := NumGet(vtbl, 3 * 8, "ptr")   ; IServiceProvider::QueryService
    hr := DllCall(fn, "ptr", shell, "ptr", sid, "ptr", iid, "ptr", ppv, "int")
    return (hr = 0) ? NumGet(ppv, 0, "ptr") : 0
}


VDInternalObjects() {
    global gVDInternal, gVDAppViews, gVDInternalChecked
    if (gVDInternalChecked)
        return gVDInternal ? {internal: gVDInternal, coll: gVDAppViews} : 0
    gVDInternalChecked := true
    gVDInternal := 0, gVDAppViews := 0
    if !VDInternalBuildOk()
        return 0
    clsid := Buffer(16, 0), iid := Buffer(16, 0), ppv := Buffer(8, 0)
    DllCall("ole32\CLSIDFromString", "wstr", "{C2F03A33-21F5-47FA-B4BB-156362A2F239}", "ptr", clsid)
    DllCall("ole32\CLSIDFromString", "wstr", "{6D5140C1-7436-11CE-8034-00AA006009FA}", "ptr", iid)
    ; CLSCTX_ALL (23): plain INPROC (1) returns REGDB_E_CLASSNOTREG here
    hr := DllCall("ole32\CoCreateInstance", "ptr", clsid, "ptr", 0, "uint", 23, "ptr", iid, "ptr", ppv, "int")
    if (hr != 0)
        return 0
    shell := NumGet(ppv, 0, "ptr")
    internal := VDQueryService(shell, "{C5E0CDCA-7B6E-41B2-9FC4-D93975CC467B}", "{53F5CA0B-158F-4124-900C-057158060B27}")
    coll := VDQueryService(shell, "{1841C6D7-4F9D-42C0-AF41-8747538F10E5}", "{1841C6D7-4F9D-42C0-AF41-8747538F10E5}")
    if (!internal || !coll)
        return 0
    gVDInternal := internal, gVDAppViews := coll
    return {internal: internal, coll: coll}
}


VDObjectId(vdPtr) {
    if !vdPtr
        return ""
    vtbl := NumGet(vdPtr, 0, "ptr")
    fn := NumGet(vtbl, 4 * 8, "ptr")   ; IVirtualDesktop::GetId
    guid := Buffer(16, 0)
    if (DllCall(fn, "ptr", vdPtr, "ptr", guid, "int") != 0)
        return ""
    return VDGuidToString(guid)
}


; All virtual desktops as GUID strings, in shell order ([] = unknown).
VDInternalList() {
    objs := VDInternalObjects()
    if !objs
        return []
    internal := objs.internal
    arrOut := Buffer(8, 0)
    vtbl := NumGet(internal, 0, "ptr")
    fn := NumGet(vtbl, 7 * 8, "ptr")   ; GetDesktops
    if (DllCall(fn, "ptr", internal, "ptr", arrOut, "int") != 0)
        return []
    arr := NumGet(arrOut, 0, "ptr")
    if !arr
        return []
    arrV := NumGet(arr, 0, "ptr")
    cnt := 0
    fnC := NumGet(arrV, 3 * 8, "ptr")  ; IObjectArray::GetCount
    if (DllCall(fnC, "ptr", arr, "int*", &cnt, "int") != 0)
        return []
    fnG := NumGet(arrV, 4 * 8, "ptr")  ; IObjectArray::GetAt
    iidVD := VDGuidBuffer("{3F07F4BE-B107-441A-AF0F-39D82529072C}")
    result := []
    Loop cnt {
        out := Buffer(8, 0)
        if (DllCall(fnG, "ptr", arr, "uint", A_Index - 1, "ptr", iidVD, "ptr", out, "int") = 0) {
            id := VDObjectId(NumGet(out, 0, "ptr"))
            if (id != "")
                result.Push(id)
        }
    }
    return result
}


VDFindDesktop(guidStr) {
    objs := VDInternalObjects()
    if !objs
        return 0
    internal := objs.internal
    guid := VDGuidBuffer(guidStr), out := Buffer(8, 0)
    vtbl := NumGet(internal, 0, "ptr")
    fn := NumGet(vtbl, 14 * 8, "ptr")  ; FindDesktop
    if (DllCall(fn, "ptr", internal, "ptr", guid, "ptr", out, "int") != 0)
        return 0
    return NumGet(out, 0, "ptr")
}


; GUID of the desktop the user is currently looking at ("" = unknown).
VDCurrentDesktopId() {
    objs := VDInternalObjects()
    if !objs
        return ""
    internal := objs.internal
    out := Buffer(8, 0)
    vtbl := NumGet(internal, 0, "ptr")
    fn := NumGet(vtbl, 6 * 8, "ptr")   ; GetCurrentDesktop
    if (DllCall(fn, "ptr", internal, "ptr", out, "int") != 0)
        return ""
    return VDObjectId(NumGet(out, 0, "ptr"))
}


; Create a desktop WITHOUT switching to it. Returns its GUID ("" on failure).
VDCreateDesktop() {
    objs := VDInternalObjects()
    if !objs
        return ""
    internal := objs.internal
    out := Buffer(8, 0)
    vtbl := NumGet(internal, 0, "ptr")
    fn := NumGet(vtbl, 11 * 8, "ptr")  ; CreateDesktop
    if (DllCall(fn, "ptr", internal, "ptr", out, "int") != 0)
        return ""
    return VDObjectId(NumGet(out, 0, "ptr"))
}


; Remove a desktop; its windows fall back to fallbackGuidStr. No switch
; happens unless the removed desktop was the current one (callers
; should refuse that case — see the agent vdremove verb).
VDRemoveDesktop(guidStr, fallbackGuidStr) {
    objs := VDInternalObjects()
    if !objs
        return false
    internal := objs.internal
    target := VDFindDesktop(guidStr), fb := VDFindDesktop(fallbackGuidStr)
    if (!target || !fb)
        return false
    vtbl := NumGet(internal, 0, "ptr")
    fn := NumGet(vtbl, 13 * 8, "ptr")  ; RemoveDesktop
    return (DllCall(fn, "ptr", internal, "ptr", target, "ptr", fb, "int") = 0)
}


; Move another process's window to a desktop WITHOUT switching to it.
; The window stays fully alive (rendering, timers) on the target
; desktop; only pixel-level input would require switching there.
VDMovetoDesktop(hwnd, guidStr) {
    objs := VDInternalObjects()
    if !objs
        return false
    internal := objs.internal, coll := objs.coll
    vd := VDFindDesktop(guidStr)
    if !vd
        return false
    viewOut := Buffer(8, 0)
    collV := NumGet(coll, 0, "ptr")
    fnV := NumGet(collV, 6 * 8, "ptr") ; IApplicationViewCollection::GetViewForHwnd
    if (DllCall(fnV, "ptr", coll, "ptr", hwnd, "ptr", viewOut, "int") != 0)
        return false
    view := NumGet(viewOut, 0, "ptr")
    if !view
        return false
    vtbl := NumGet(internal, 0, "ptr")
    fn := NumGet(vtbl, 4 * 8, "ptr")   ; MoveViewToDesktop
    return (DllCall(fn, "ptr", internal, "ptr", view, "ptr", vd, "int") = 0)
}
; ---- end lib\win32.ahk ----
; ---- begin lib\grid.ahk ----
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


; The empty parts of the grid, in fill order. Each region is a
; rectangle: {l, t, r, b, cells}.
FreeRegions(cells, occ, allowMerge := true) {
    byKey := Map()
    free := Map()
    waL := waT := 0, waR := waB := 0
    nCol := 0, nRow := 0
    firstCell := true
    for cell in cells {
        key := cell.ci "," cell.ri
        byKey[key] := cell
        nCol := Max(nCol, cell.ci), nRow := Max(nRow, cell.ri)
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
    ; Which rung is the current grid? Merge candidates are that rung and
    ; coarser ones (their slots are unions of current cells).
    curRungIdx := LadderRungs(wa).Length
    for idx, rung in LadderRungs(wa) {
        if ((rung.cols.Length - 1) = nCol && (rung.rows.Length - 1) = nRow) {
            curRungIdx := idx
            break
        }
    }
    regions := []
    taken := Map()
    for cell in cells {
        key := cell.ci "," cell.ri
        if !free.Has(key) || taken.Has(key)
            continue
        c0 := cell.ci, c1 := cell.ci, r0 := cell.ri, r1 := cell.ri
        if allowMerge {
            ; Largest fully-free ladder slot containing the seed cell
            ; wins (coarsest rung first). Greedy maximal growth overshoots:
            ; with cells above/below also free (the dragged window is
            ; excluded from occ during a drag) it grows past a valid band
            ; into a non-slot rectangle and falls back to one small cell,
            ; so e.g. the middle band could never be re-taken as 1/3.
            ; Slot containment cannot overshoot: bands are tried whole,
            ; then finer slots, and a slot taken whole is a real slot.
            seedCx := (cell.l + cell.r) // 2
            seedCy := (cell.t + cell.b) // 2
            for rungIdx, rung in LadderRungs(wa) {
                if (rungIdx > curRungIdx)
                    break
                slot := 0
                for sc in GridCells(rung, wa) {
                    if (seedCx >= sc.l && seedCx < sc.r && seedCy >= sc.t && seedCy < sc.b) {
                        slot := sc
                        break
                    }
                }
                if !slot
                    continue
                okAll := true
                mC0 := cell.ci, mC1 := cell.ci, mR0 := cell.ri, mR1 := cell.ri
                for mc in cells {
                    mcx := (mc.l + mc.r) // 2
                    mcy := (mc.t + mc.b) // 2
                    if (mcx < slot.l || mcx > slot.r || mcy < slot.t || mcy > slot.b)
                        continue
                    if (!free.Has(mc.ci "," mc.ri) || taken.Has(mc.ci "," mc.ri)) {
                        okAll := false
                        break
                    }
                    mC0 := Min(mC0, mc.ci), mC1 := Max(mC1, mc.ci)
                    mR0 := Min(mR0, mc.ri), mR1 := Max(mR1, mc.ri)
                }
                if okAll {
                    c0 := mC0, c1 := mC1, r0 := mR0, r1 := mR1
                    break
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
; ---- end lib\grid.ahk ----
; ---- begin lib\agents.ahk ----
; OpenHere — agents module
; Part of the v1.0.0 module split. See src/OpenHere.ahk.

; Walk the parent-process chain to tell whether this window came from a
; coding agent. Playwright browsers and test terminals are children of the
; agent's node/python process, so they inherit an agent ancestor.
AgentProcessInfo(pid) {
    h := DllCall("CreateToolhelp32Snapshot", "uint", 0x2, "uint", 0, "ptr")
    if (h = -1 || h = 0)
        return false
    pe := Buffer(568, 0)
    NumPut("UInt", 568, pe, 0)
    result := false
    if DllCall("Process32FirstW", "ptr", h, "ptr", pe) {
        Loop {
            if (NumGet(pe, 8, "UInt") = pid) {
                result := {parent: NumGet(pe, 32, "UInt"),
                           name: StrGet(pe.Ptr + 44, 260, "UTF-16")}
                break
            }
            if !DllCall("Process32NextW", "ptr", h, "ptr", pe)
                break
        }
    }
    DllCall("CloseHandle", "ptr", h)
    return result
}


; Permission prompts and "extract file" style dialogs must stay visible —
; they are owned popups, not test windows the agent opened on purpose.
IsPopupDialog(hwnd) {
    if DllCall("GetWindow", "ptr", hwnd, "uint", GW_OWNER, "ptr")
        return true
    if (WinGetClass(hwnd) = "#32770")
        return true
    if DllCall("GetWindowTextLengthW", "ptr", hwnd, "int") = 0
        return true
    return false
}


IsAgentWindow(hwnd) {
    global gAgentProcs
    pid := 0
    DllCall("GetWindowThreadProcessId", "ptr", hwnd, "uint*", &pid, "uint")
    if !pid
        return false
    Loop 10 {
        info := AgentProcessInfo(pid)
        if !info
            return false
        for p in gAgentProcs
            if (StrLower(info.name) = p)
                return true
        if (!info.parent || info.parent = pid)
            return false
        pid := info.parent
    }
    return false
}


MonitorIndexFromHandle(hMon) {
    mi := Buffer(40, 0)
    NumPut("UInt", 40, mi, 0)
    DllCall("GetMonitorInfoW", "ptr", hMon, "ptr", mi, "ptr")
    Loop MonitorGetCount() {
        MonitorGet(A_Index, &l, &t, &r, &b)
        if (NumGet(mi, 4, "Int") = l && NumGet(mi, 8, "Int") = t
            && NumGet(mi, 12, "Int") = r && NumGet(mi, 16, "Int") = b)
            return A_Index
    }
    return 1
}


LeastCrowdedMonitor() {
    counts := Map()
    Loop MonitorGetCount()
        counts[A_Index] := 0
    for h in WinGetList() {
        if !DllCall("IsWindowVisible", "ptr", h, "int")
            continue
        if (WinGetMinMax(h) = -1)   ; minimized windows occupy nothing
            continue
        cloaked := 0
        DllCall("dwmapi\DwmGetWindowAttribute", "ptr", h, "uint", DWMWA_CLOAKED,
                "uint*", &cloaked, "uint", 4, "int")
        if (cloaked != 0)           ; windows on other virtual desktops
            continue
        cls := WinGetClass(h)
        if (cls = "Shell_TrayWnd" || cls = "Shell_SecondaryTrayWnd"
            || cls = "Progman" || cls = "WorkerW" || cls = "CEF-OSC-WIDGET")
            continue
        idx := MonitorIndexFromHandle(DllCall("MonitorFromWindow", "ptr", h, "uint", 2, "ptr"))
        counts[idx] := counts[idx] + 1
    }
    best := 1
    for idx, n in counts
        if (n < counts[best])
            best := idx
    MonitorGet(best, &l, &t, &r, &b)
    return DllCall("MonitorFromPoint", "int64", (((t + b) // 2) << 32) | (((l + r) // 2) & 0xFFFFFFFF),
                   "uint", 2, "ptr")
}


; Put an agent window somewhere it will not distract: small, on the least
; crowded monitor, behind the active window, and with no activation.
QuietAgentWindow(hwnd, mon) {
    wa := MonitorWorkArea(mon)
    occ := CollectOccupied(mon, hwnd, wa)
    spot := FindSmallSpot(wa, occ)
    SetWindowPosRect(hwnd, spot.l, spot.t, spot.r - spot.l, spot.b - spot.t, false)
    DllCall("SetWindowPos", "ptr", hwnd, "ptr", 1,   ; HWND_BOTTOM
            "int", 0, "int", 0, "int", 0, "int", 0,
            "uint", SWP_NOSIZE | SWP_NOMOVE | SWP_NOACTIVATE | SWP_NOOWNERZORDER, "int")
    ; Remember the placement: a later SHOW event must not move it again.
    MarkPlaced(hwnd, mon, "")
    Log("agent window " hwnd " (" WinGetProcessName(hwnd) ") placed quietly on " Hex(mon))
}


; Agents can write commands here, one per line:
;   quiet on|off
;   quiet proc:<name.exe> on|off
;   top|bottom|below|above|focus|snap <match>
;   group <match> [<match> ...]
;   vdnew                      create a virtual desktop (no switch)
;   vdmove <index> <match>     move matched window to desktop <index> (no switch)
;   vdremove <index>           remove desktop <index> (refuses the current one)
; <match>: proc:<name.exe> | pid:<n> | title substring (legacy form)
ParseAgentCommand(line) {
    line := Trim(line)
    if (line = "")
        return 0
    sp := InStr(line, " ")
    cmd := StrLower(sp ? SubStr(line, 1, sp - 1) : line)
    arg := sp ? Trim(SubStr(line, sp + 1)) : ""
    return {cmd: cmd, arg: arg}
}


AgentWindowMatches(hwnd, spec) {
    low := StrLower(spec)
    if (SubStr(low, 1, 5) = "proc:")
        return (StrLower(WinGetProcessName(hwnd)) = StrLower(Trim(SubStr(spec, 6))))
    if (SubStr(low, 1, 4) = "pid:") {
        try return (WindowPid(hwnd) = Integer(Trim(SubStr(spec, 5))))
        catch
            return false
    }
    return InStr(StrLower(WinGetTitle(hwnd)), low) != 0
}


AgentMatchWindows(spec) {
    result := []
    if (spec = "")
        return result
    ; Win32AllWindows, not WinGetList: cloaked windows parked on other
    ; virtual desktops must stay addressable by agents.
    for h in Win32AllWindows() {
        if !DllCall("IsWindowVisible", "ptr", h, "int")
            continue
        try {
            if AgentWindowMatches(h, spec)
                result.Push(h)
        }
    }
    return result
}


; Quiet applies globally unless a per-process entry overrides it.
AgentQuietApplies(proc) {
    global gAgentQuiet, gAgentQuietProcs
    if (gAgentQuietProcs.Has(proc))
        return gAgentQuietProcs[proc]
    return gAgentQuiet
}


AgentSetZOrder(hwnd, insertAfter) {
    DllCall("SetWindowPos", "ptr", hwnd, "ptr", insertAfter,
            "int", 0, "int", 0, "int", 0, "int", 0,
            "uint", SWP_NOSIZE | SWP_NOMOVE | SWP_NOACTIVATE | SWP_NOOWNERZORDER, "int")
}


PollAgentCommands() {
    global gAgentCmdFile, gAgentQuiet, gAgentQuietProcs, gGroupSel, gGroupMode
    if (!gAgentCmdFile || !FileExist(gAgentCmdFile))
        return
    ; Rename-to-consume: appends landing during the read create a
    ; fresh cmd file instead of being lost between read and delete.
    processing := gAgentCmdFile ".processing"
    try FileMove(gAgentCmdFile, processing, 1)
    catch
        return
    content := ""
    try content := FileRead(processing)
    try FileDelete(processing)
    Loop Parse, content, "`n", "`r" {
        parsed := ParseAgentCommand(A_LoopField)
        if !parsed
            continue
        cmd := parsed.cmd, arg := parsed.arg
        if (cmd = "quiet") {
            low := StrLower(arg)
            if (SubStr(low, 1, 5) = "proc:") {
                parts := StrSplit(Trim(SubStr(arg, 6)), " ", " `t")
                pname := StrLower(parts[1])
                pon := !(parts.Length > 1 && StrLower(parts[2]) = "off")
                if (pname != "") {
                    gAgentQuietProcs[pname] := pon
                    Log("agent quiet proc " pname " = " pon)
                }
            } else {
                gAgentQuiet := !(low = "off")
                Log("agent quiet mode = " gAgentQuiet)
            }
        } else if (cmd = "bottom" || cmd = "top" || cmd = "below" || cmd = "above") {
            ; HWND_BOTTOM=1, HWND_TOP=-1. Passing 0 here made the
            ; window permanently TOPMOST instead of merely on top.
            insertAfter := (cmd = "bottom") ? 1 : -1
            if (cmd = "below" || cmd = "above") {
                fg := WinExist("A")
                if (cmd = "below")
                    insertAfter := fg ? fg : 1
                else
                    insertAfter := fg ? (DllCall("GetWindow", "ptr", fg, "uint", 2, "ptr") || -1) : -1
            }
            for h in AgentMatchWindows(arg)
                AgentSetZOrder(h, insertAfter)
        } else if (cmd = "focus") {
            for h in AgentMatchWindows(arg) {
                try WinActivate(h)
                break
            }
        } else if (cmd = "snap") {
            for h in AgentMatchWindows(arg)
                SnapWindow(h)
        } else if (cmd = "vdnew") {
            newId := VDCreateDesktop()
            Log("agent vdnew: " (newId ? newId : "failed (internal VD API unavailable on this build)"))
        } else if (cmd = "vdmove") {
            ; vdmove <index> <match...>: send the window to that desktop
            ; without switching the user there. Index is 0-based in
            ; shell order (the order Task View shows).
            parts := StrSplit(arg, " ", " `t")
            if (parts.Length >= 2 && parts[1] ~= "^\d+$") {
                idx := Integer(parts[1])
                match := ""
                Loop (parts.Length - 1)
                    match .= (A_Index > 1 ? " " : "") . parts[A_Index + 1]
                guids := VDInternalList()
                if (idx < 0 || idx >= guids.Length) {
                    Log("agent vdmove: bad desktop index " idx " (" guids.Length " desktops)")
                } else {
                    for h in AgentMatchWindows(match) {
                        ok := VDMovetoDesktop(h, guids[idx + 1])
                        Log("agent vdmove: window " h " -> desktop " idx " ok=" ok)
                        break
                    }
                }
            } else {
                Log("agent vdmove needs: vdmove <index> <match>")
            }
        } else if (cmd = "vdremove") {
            if (arg ~= "^\d+$") {
                idx := Integer(arg)
                guids := VDInternalList()
                if (idx < 0 || idx >= guids.Length || guids.Length < 2) {
                    Log("agent vdremove: bad desktop index " idx " (" guids.Length " desktops)")
                } else if (guids[idx + 1] = VDCurrentDesktopId()) {
                    ; Removing the visible desktop would switch the user.
                    Log("agent vdremove: refusing to remove the current desktop")
                } else {
                    fb := (idx = 0) ? guids[2] : guids[1]
                    Log("agent vdremove: desktop " idx " removed=" VDRemoveDesktop(guids[idx + 1], fb))
                }
            } else {
                Log("agent vdremove needs: vdremove <index>")
            }
        } else if (cmd = "group") {
            members := []
            Loop Parse, arg, " ", "`t" {
                token := Trim(A_LoopField)
                if (token = "")
                    continue
                for h in AgentMatchWindows(token) {
                    dup := false
                    for m in members
                        if (m = h)
                            dup := true
                    if !dup
                        members.Push(h)
                }
                if (members.Length >= 12)
                    break
            }
            if (members.Length >= 2) {
                gGroupSel := members
                gGroupMode := true
                ConfirmGroup()
                Log("agent group created: " members.Length " members")
            } else {
                Log("agent group needs 2+ matched windows (" members.Length ")")
            }
        }
    }
}
; ---- end lib\agents.ahk ----
; ---- begin lib\placement.ahk ----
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
; ---- end lib\placement.ahk ----
; ---- begin lib\restore.ahk ----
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
; ---- end lib\restore.ahk ----
; ---- begin lib\drag.ahk ----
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
; ---- end lib\drag.ahk ----
; ---- begin lib\tray.ahk ----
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
; ---- end lib\tray.ahk ----
; ---- begin lib\groups.ahk ----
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
        SaveGroups()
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
    SaveGroups()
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
    ; Remote group (members parked on another virtual desktop): the
    ; bar must be created as a normal overlapped window. The shell only
    ; tracks overlapped windows as movable ApplicationViews; a
    ; captionless popup/ToolWindow Gui cannot be moved between
    ; desktops at all (verified live). Caption is stripped after the
    ; move below. Same-desktop groups keep the popup form.
    dg := ""
    if (grp.active >= 1 && grp.active <= n)
        dg := WindowDesktopId(grp.members[grp.active])
    remoteDg := (dg != "" && dg != VDCurrentDesktopId()) ? dg : ""
    grp.barRemote := (remoteDg != "")
    ; WS_EX_LAYERED also keeps a window out of ApplicationViews
    ; (verified), so the remote variant starts unlayered and gains
    ; the layered style back only after the move below.
    if (remoteDg != "")
        g := Gui("+AlwaysOnTop", "OpenHere group")
    else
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
    grp.tabRects := []
    i := 0
    while (i < vis && grp.offset + i < n) {
        idx := grp.offset + i + 1
        title := WinGetTitle(grp.members[idx])
        if (StrLen(title) > 16)
            title := SubStr(title, 1, 15) "…"
        color := (idx = grp.active) ? "4FC1FF" : "B4B4B4"
        tab := g.Add("Text", "x" x " y4 w" tabW " h18 Center c" color, title)
        tab.OnEvent("Click", ActivateMember.Bind(grp, idx))
        grp.tabRects.Push({idx: idx, l: grp.cell.l + x, r: grp.cell.l + x + tabW,
                           t: grp.cell.t, b: grp.cell.t + 26})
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
    if (remoteDg != "") {
        moved := false
        Loop 4 {
            if VDMovetoDesktop(g.Hwnd, remoteDg) {
                moved := true
                break
            }
            Sleep(60 * A_Index)
        }
        if moved {
            ; Caption/thickframe off now that the window lives on the
            ; members' desktop; membership survives the style change.
            style := DllCall("GetWindowLongPtrW", "ptr", g.Hwnd, "int", -16, "ptr")
            DllCall("SetWindowLongPtrW", "ptr", g.Hwnd, "int", -16, "ptr",
                    style & ~(0x00C00000 | 0x00040000 | 0x00010000 | 0x00020000 | 0x00080000))
            ex := DllCall("GetWindowLongPtrW", "ptr", g.Hwnd, "int", -20, "ptr")
            DllCall("SetWindowLongPtrW", "ptr", g.Hwnd, "int", -20, "ptr", ex | 0x80000)
            DllCall("SetWindowPos", "ptr", g.Hwnd, "ptr", 0, "int", 0, "int", 0,
                    "int", 0, "int", 0, "uint", 0x37, "int")
        } else {
            ; Never strand the bar on the user's visible desktop.
            try g.Hide()
            grp.shown := false
            Log("group bar: could not move to members' desktop; bar hidden")
        }
    }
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


; Move a member to a new tab position (1-based), remapping the speaker.
ReorderMember(grp, fromIdx, toIdx) {
    n := grp.members.Length
    if (fromIdx < 1 || fromIdx > n || toIdx < 1 || toIdx > n || fromIdx = toIdx)
        return
    m := grp.members[fromIdx]
    grp.members.RemoveAt(fromIdx)
    grp.members.InsertAt(toIdx, m)
    if (grp.active = fromIdx)
        grp.active := toIdx
    else if (fromIdx < grp.active && grp.active <= toIdx)
        grp.active -= 1
    else if (toIdx <= grp.active && grp.active < fromIdx)
        grp.active += 1
    grp.needRender := true
    SaveGroups()
    Log("group tab reordered: " fromIdx " -> " toIdx)
}


; Dragging a tab left/right reorders it. Mouse-down records the tab
; under the cursor (screen rects from the last render); mouse-up
; drops it at the position implied by the cursor, or does nothing
; when the pointer barely moved (the normal Click still activates).
BarMouseDown(wParam, lParam, msg, hwnd) {
    global gGroups, gBarDragGrp, gBarDragIdx, gBarDragX
    pt := CursorPoint()
    for grp in gGroups {
        if !grp.HasOwnProp("tabRects")
            continue
        for tr in grp.tabRects {
            if (pt.x >= tr.l && pt.x <= tr.r && pt.y >= tr.t && pt.y <= tr.b) {
                gBarDragGrp := grp
                gBarDragIdx := tr.idx
                gBarDragX := pt.x
                return
            }
        }
    }
}


BarMouseUp(wParam, lParam, msg, hwnd) {
    global gBarDragGrp, gBarDragIdx, gBarDragX
    if !gBarDragGrp
        return
    grp := gBarDragGrp, fromIdx := gBarDragIdx, startX := gBarDragX
    gBarDragGrp := 0, gBarDragIdx := 0, gBarDragX := 0
    pt := CursorPoint()
    if (Abs(pt.x - startX) < 16)
        return   ; it was a click, not a drag: the tab Click handler runs
    toIdx := fromIdx
    for tr in grp.tabRects {
        if (pt.x > (tr.l + tr.r) // 2)
            toIdx := tr.idx
    }
    ReorderMember(grp, fromIdx, toIdx)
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
    SaveGroups()
}


Ungroup(grp) {
    global
    for i, g in gGroups
        if (g = grp) {
            gGroups.RemoveAt(i)
            break
        }
    SaveGroups()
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


; ------------------------------------------------------------
; Persistence: groups survive an OpenHere restart. Members are
; matched by pid + title (pid alone collides for multi-window apps
; like Windows Terminal; title alone collides across apps). A member
; already matched once in this restore is not reused for the next.
; ------------------------------------------------------------
GroupsPath() {
    return A_ScriptDir "\openhere.groups"
}


SanitizeGroupTitle(t) {
    t := StrReplace(t, "`t", " ")
    t := StrReplace(t, "`r", " ")
    t := StrReplace(t, "`n", " ")
    return t
}


SaveGroups() {
    global gGroups
    path := GroupsPath()
    if (gGroups.Length = 0) {
        try FileDelete(path)
        return
    }
    text := "v1`n"
    for grp in gGroups {
        text .= "group`t" grp.cell.l "," grp.cell.t "," grp.cell.r "," grp.cell.b "`t" grp.active "`n"
        for m in grp.members
            text .= "member`t" WindowPid(m) "`t" SanitizeGroupTitle(WinGetTitle(m)) "`n"
        text .= "end`n"
    }
    try {
        f := FileOpen(path, "w", "UTF-8")
        f.Write(text)
        f.Close()
    }
}


RestoreGroups() {
    global gGroups
    path := GroupsPath()
    if !FileExist(path)
        return
    content := ""
    try content := FileRead(path)
    if (content = "")
        return
    raw := []
    cur := 0
    Loop Parse, content, "`n", "`r" {
        parts := StrSplit(A_LoopField, "`t")
        if (parts.Length = 0)
            continue
        if (parts[1] = "group" && parts.Length >= 3) {
            cur := {cellStr: parts[2], active: Integer(parts[3]), members: []}
        } else if (parts[1] = "member" && cur && parts.Length >= 3) {
            cur.members.Push({pid: Integer(parts[2]), title: parts[3]})
        } else if (parts[1] = "end" && cur) {
            raw.Push(cur)
            cur := 0
        }
    }
    restored := 0
    for rg in raw {
        hwnds := []
        used := Map()
        for mem in rg.members {
            found := 0
            for h in Win32AllWindows() {
                if (used.Has(h) || !DllCall("IsWindow", "ptr", h))
                    continue
                try {
                    if (WindowPid(h) = mem.pid && SanitizeGroupTitle(WinGetTitle(h)) = mem.title) {
                        found := h
                        break
                    }
                }
            }
            if !found {
                ; pid changed across a reboot: unique title match only
                cand := 0, count := 0
                for h in Win32AllWindows() {
                    if (used.Has(h) || !DllCall("IsWindow", "ptr", h))
                        continue
                    try {
                        if (SanitizeGroupTitle(WinGetTitle(h)) = mem.title && mem.title != "") {
                            cand := h
                            count++
                        }
                    }
                }
                if (count = 1)
                    found := cand
            }
            if found {
                hwnds.Push(found)
                used[found] := true
            }
        }
        if (hwnds.Length < 2)
            continue
        cell := 0
        nums := StrSplit(rg.cellStr, ",")
        if (nums.Length = 4) {
            try cell := {l: Integer(nums[1]), t: Integer(nums[2]), r: Integer(nums[3]), b: Integer(nums[4])}
        }
        if (!cell || cell.r <= cell.l || cell.b <= cell.t) {
            rc0 := VisibleRect(hwnds[1])
            cell := {l: rc0.left, t: rc0.top, r: rc0.right, b: rc0.bottom}
        }
        act := Max(1, Min(rg.active, hwnds.Length))
        grp := {members: hwnds, active: act, cell: cell,
                gui: 0, shown: true, offset: 0, needRender: false}
        try RenderBar(grp)
        gGroups.Push(grp)
        restored++
    }
    if restored
        Log("restored " restored " group(s) from disk")
}


MaintainGroups() {
    global gGroups, gBarVisibility
    if (gGroups.Length = 0)
        return
    fg := WinExist("A")
    alive := []
    grpChanged := false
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
                    grpChanged := true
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
                grpChanged := true
            }
        }
        if (grp.members.Length < 2) {
            try grp.gui.Destroy()
            grp.gui := 0
            grp.shown := false
            grpChanged := true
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
        if (vis && grp.HasOwnProp("barRemote") && grp.barRemote && grp.gui
            && grp.active >= 1 && grp.active <= grp.members.Length) {
            spkDg := WindowDesktopId(grp.members[grp.active])
            if (spkDg != "" && WindowDesktopId(grp.gui.Hwnd) != spkDg)
                vis := false   ; bar not on the members' desktop yet: never show it here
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
    if grpChanged
        SaveGroups()
}
; ---- end lib\groups.ahk ----
; ---- begin lib\taskbar.ahk ----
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
; ---- end lib\taskbar.ahk ----
; ---- begin lib\switcher.ahk ----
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
; ---- end lib\switcher.ahk ----

; ------------------------------------------------------------
; Start
; ------------------------------------------------------------
LoadConfig()
try ApplyRunAtStartup()   ; self-heal the Run key (path/AHK may have moved)
catch Error as err
    Log("autostart registration failed: " err.Message)
BuildTray()
CoordMode "Mouse", "Screen"   ; v2 defaults to Client-relative — placement needs screen coords
Persistent()   ; v2: tray-only scripts exit when startup ends unless marked persistent
SetTimer(Watchdog, 400)   ; drains the deferred re-check / re-assert queue + group upkeep
SetTimer(DragWatch, 60)   ; track live drags, suspend placement, snap on drop
SetTimer(WatchUserShape, 60)   ; a window the user is resizing is theirs, not ours
WarmupSeen()   ; never treat the windows you already had as "new" on launch
RestoreGroups()   ; groups saved by a previous run (matched by pid+title)
SetTimer(SweepNewWindows, 700)   ; hook fallback: catch windows the hook missed
RegisterHotkeys()
OnExit(GroupCleanupExit)   ; restore minimized group members on quit
OnMessage(0x201, BarMouseDown)   ; tab drag-reorder tracking
OnMessage(0x202, BarMouseUp)
; Tray left-click toggle lives in BuildTray (ClickCount=1 + Default item).
; Do NOT also register OnMessage(0x404): the menu fires on WM_LBUTTONDOWN
; and an OnMessage UP handler would toggle a second time per click.
try WriteToggleHelper()
catch Error as err
    Log("toggle helper failed: " err.Message)
try EnsureDesktopShortcut()
catch Error as err
    Log("desktop shortcut failed: " err.Message)
gHookCallback := CallbackCreate(OnWinShow)
gHookHandle := DllCall("SetWinEventHook",
    "uint", EVENT_OBJECT_SHOW, "uint", EVENT_OBJECT_SHOW,
    "ptr", 0, "ptr", gHookCallback,
    "uint", 0, "uint", 0,
    "uint", WINEVENT_OUTOFCONTEXT | WINEVENT_SKIPOWNPROCESS, "ptr")
if !gHookHandle
    Log("SetWinEventHook FAILED — falling back is required (this should not happen)")
gDestroyCallback := CallbackCreate(OnWinDestroy)
gDestroyHandle := DllCall("SetWinEventHook",
    "uint", 0x8001, "uint", 0x8001,   ; EVENT_OBJECT_DESTROY
    "ptr", 0, "ptr", gDestroyCallback,
    "uint", 0, "uint", 0,
    "uint", WINEVENT_OUTOFCONTEXT | WINEVENT_SKIPOWNPROCESS, "ptr")
if !gDestroyHandle
    Log("destroy hook FAILED — recycled handles rely on pid checks alone")
Log("OpenHere running; hook=" Hex(gHookHandle) " ini=" ConfigPath())
Log("main screen=" Hex(PrimaryMonitor()) " (the one with the primary taskbar)")

; ============================================================
;  Grouping — press the group hotkey, click the windows you want
;  (translucent highlight, click again to unselect), press the
;  hotkey again to confirm. Members stack into one cell with a
;  floating tab bar: click a tab to switch, arrows when there are
;  more tabs than fit, bar visible only while a member is active.
;  Vocabulary borrowed from agent-bus: a group is a room; the
;  active member is the speaker.
; ============================================================

#HotIf gGroupMode
; No ~ prefix: selection clicks are swallowed in group mode so they
; never reach the window being clicked (no accidental link clicks).
LButton::GroupModeClick()
Esc::GroupEsc()
#HotIf
