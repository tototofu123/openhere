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