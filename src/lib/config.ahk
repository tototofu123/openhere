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
    "; enable/disable the whole app",
    "enabled_hotkey=^!o",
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
    "[media]",
    "; extra process names treated as media players (comma-separated):",
    "; a monitor where one covers 70%+ is protected from new windows",
    "; (fullscreen coverage protects any monitor regardless)",
    "processes=",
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


LoadConfig() {
    global
    path := ConfigPath()
    if !FileExist(path)
        WriteDefaultConfig(path)

    gEnabled := IniRead(path, "general", "enabled", "1") = "1"
    gPlacement := IniRead(path, "general", "placement", "snap")
    gDebug := IniRead(path, "debug", "log", "0") = "1"
    gLogPath := A_ScriptDir "\openhere.log"
    gGroupHotkey := IniRead(path, "grouping", "hotkey", "^!g")
    gEnabledHotkey := IniRead(path, "grouping", "enabled_hotkey", "^!o")
    gMediaProcs := Map()
    for mp in StrSplit(IniRead(path, "media", "processes", ""), ",", " \t") {
        mp := StrLower(Trim(mp))
        if (mp != "")
            gMediaProcs[mp] := true
    }
    for mp in ["vlc.exe", "mpv.exe", "potplayermini64.exe", "potplayermini.exe",
               "wmplayer.exe", "mpc-hc64.exe", "mpc-hc.exe", "spotify.exe", "itunes.exe"]
        gMediaProcs[mp] := true
    gSnapHotkey := IniRead(path, "grouping", "snap_hotkey", "^!s")
    gTidyHotkey := IniRead(path, "grouping", "tidy_hotkey", "^!t")
    gTaskbarHotkey := IniRead(path, "grouping", "taskbar_hotkey", "^!b")
    gGroupStyle := IniRead(path, "grouping", "mode", "overlap")
    gBarVisibility := IniRead(path, "grouping", "bar_visibility", "always")
    gActivateOnMove := IniRead(path, "general", "activate_on_move", "1") = "1"
    gRunAtStartup := IniRead(path, "general", "run_at_startup", "1") = "1"
    gAgentQuiet := IniRead(path, "agent", "quiet", "1") = "1"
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
        name := StrLower(RTrim(SubStr(line, 1, eq - 1)))
        rule := LTrim(SubStr(line, eq + 1))
        if (name != "")
            gRules[name] := rule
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