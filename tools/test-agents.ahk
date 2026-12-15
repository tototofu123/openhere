#Requires AutoHotkey v2.0
; Live checks for agent control: command parsing, window matching,
; below/above z-ordering relative to the foreground window, per-process
; quiet overrides, programmatic grouping, and raise/lower-by-one.
; Run with: AutoHotkey64.exe /ErrorStdOut tools\test-agents.ahk
#Include test-globals.ahk
#Include ..\src\lib\win32.ahk
#Include ..\src\lib\grid.ahk
#Include ..\src\lib\groups.ahk
#Include ..\src\lib\taskbar.ahk
#Include ..\src\lib\agents.ahk
#Include ..\src\lib\tray.ahk

; stubs for parts that live in other modules
Log(text) {
}
WinRestoreGuarded(hwnd) {
    try WinRestore(hwnd)
}
IsBrowserProc(proc) => false
IsSelfManagingProc(proc) => false
TrackPlacement(hwnd, mon, desired) {
}
MarkPlaced(hwnd, mon, desired) {
}
ScheduleReassert(hwnd, mon, attempt, desired, checks := 3) {
}
QueueDeferred(hwnd, kind, mon := 0, attempt := 0, arg := "", wait := 0, checks := 0, pid := 0) {
}
MonitorProtected(mon, excludeHwnd) => false
ShowWindowSwitcher(*) {
}
ConfigPath() {
    return A_Temp "\oh-test.ini"
}
SetRunAtStartup(enabled) {
}
WriteDefaultConfig(path) {
}
ApplyRunAtStartup() {
}
LoadConfig() {
}

out := ""
Say(v) {
    global out
    out .= v "`n"
}
fail := 0
Check(ok, label) {
    global fail
    if !ok
        fail++
    Say((ok ? "PASS " : "FAIL ") label)
}

ZOrderIndex(hwnd) {
    cur := DllCall("GetTopWindow", "ptr", 0, "ptr")
    i := 0
    while (cur && i < 2000) {
        if (cur = hwnd)
            return i
        cur := DllCall("GetWindow", "ptr", cur, "uint", 2, "ptr")
        i++
    }
    return -1
}

guis := []
MakeWin(title, l, t) {
    global guis
    g := Gui(, title)
    g.Add("Text",, title)
    g.Show("x" l " y" t " w700 h500 NA")
    guis.Push(g)
    Sleep(200)
    return g.Hwnd
}

hA := MakeWin("AgentProbe Alpha", 100, 100)
hB := MakeWin("AgentProbe Beta", 900, 100)
hC := MakeWin("AgentProbe Gamma", 500, 700)
Check(hA && hB && hC, "created three probe windows")

; --- command parsing ---------------------------------------------------
p := ParseAgentCommand("below proc:chrome.exe")
Check(p && p.cmd = "below" && p.arg = "proc:chrome.exe", "parser splits command and proc match")
p := ParseAgentCommand("  TOP  My Title Here ")
Check(p && p.cmd = "top" && p.arg = "My Title Here", "parser trims and lowercases the command")
Check(!ParseAgentCommand("   "), "blank line parses to nothing")

; --- matching ----------------------------------------------------------
Check(AgentWindowMatches(hA, "alpha"), "title substring matches case-insensitively")
Check(!AgentWindowMatches(hA, "beta"), "title substring does not over-match")
Check(AgentWindowMatches(hA, "proc:autohotkey64.exe"), "proc match by process name")
Check(!AgentWindowMatches(hA, "proc:chrome.exe"), "proc match rejects other processes")
Check(AgentWindowMatches(hA, "pid:" WindowPid(hA)), "pid match by process id")
Check(!AgentWindowMatches(hA, "pid:999999999"), "pid match rejects a wrong pid")

; --- virtual desktop detection (fail-soft COM) --------------------------
Check(WindowOnCurrentDesktop(hA) = 1, "a window on this desktop reads as current")
vdId := WindowDesktopId(hA)
Check(SubStr(vdId, 1, 1) = "{" && InStr(vdId, "-") > 0, "window desktop id resolves to a GUID")

; --- below/above relative to the foreground window ----------------------
gAgentCmdFile := A_Temp "\oh-agent.cmd"
WriteCmd(text) {
    global gAgentCmdFile
    try FileDelete(gAgentCmdFile)
    FileAppend(text, gAgentCmdFile, "UTF-8")
}
ActivateForTaskbar(hC)
Sleep(250)
Check(WinExist("A") = hC, "foreground window is the fixture window")
WriteCmd("below Alpha`n")
PollAgentCommands()
Sleep(150)
Check(DllCall("GetWindow", "ptr", hC, "uint", 2, "ptr") = hA,
    "below puts the window directly under the foreground window")
WriteCmd("above Beta`n")
PollAgentCommands()
Sleep(150)
Check(DllCall("GetWindow", "ptr", hA, "uint", 2, "ptr") = hB,
    "above puts the window directly above the foreground window's below-neighbor")

; --- raise/lower by one step --------------------------------------------
AgentSetZOrder(hC, -1)
AgentSetZOrder(hA, hC)
AgentSetZOrder(hB, hA)
Sleep(150)
Check(ZOrderIndex(hC) < ZOrderIndex(hA) && ZOrderIndex(hA) < ZOrderIndex(hB),
    "z-order fixture is C above A above B")
ZOrderLower(hC)
Sleep(150)
Check(ZOrderIndex(hA) < ZOrderIndex(hC) && ZOrderIndex(hC) < ZOrderIndex(hB),
    "lower moves the active window one step down")
ZOrderRaise(hB)
Sleep(150)
Check(ZOrderIndex(hA) < ZOrderIndex(hB) && ZOrderIndex(hB) < ZOrderIndex(hC),
    "raise moves the window one step up")

; --- per-process quiet overrides -----------------------------------------
gAgentQuiet := false
gAgentQuietProcs := Map()
WriteCmd("quiet proc:fake.exe on`nquiet proc:other.exe off`nquiet on`n")
PollAgentCommands()
Check(AgentQuietApplies("fake.exe"), "quiet proc:on applies")
Check(!AgentQuietApplies("other.exe"), "quiet proc:off beats the global on")
Check(AgentQuietApplies("anything.exe"), "global quiet still applies without an override")

; --- agent-created group ---------------------------------------------------
gGroups := []
WriteCmd("group Alpha Beta`n")
PollAgentCommands()
Sleep(200)
gOk := (gGroups.Length = 1 && gGroups[1].members.Length = 2)
Check(gOk, "agent group command creates a two-member group")
if (gOk) {
    hasA := false, hasB := false
    for m in gGroups[1].members {
        if (m = hA)
            hasA := true
        if (m = hB)
            hasB := true
    }
    Check(hasA && hasB, "the group contains the matched windows")
    Ungroup(gGroups[1])
}

; --- runtime tray icon generation (single-file download has no assets) --
iconPath := A_Temp "\oh-test-icon.ico"
Check(WriteStateIcon(iconPath, 0x35, 0xC7, 0x59), "runtime icon generation succeeds")
if FileExist(iconPath) {
    Check(FileGetSize(iconPath) = 4286, "generated icon has the expected size")
    ib := Buffer(6, 0)
    try {
        f := FileOpen(iconPath, "r")
        f.RawRead(ib, 6)
        f.Close()
    }
    Check(NumGet(ib, 2, "UShort") = 1 && NumGet(ib, 4, "UShort") = 1,
        "generated icon header is a valid one-image ICO")
    try FileDelete(iconPath)
}

for g in guis
    try g.Destroy()
Say("failures=" fail)
FileAppend(out, A_Temp "\oh-test-agents.txt")
ExitApp(fail ? 1 : 0)
