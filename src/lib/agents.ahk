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
    for h in WinGetList() {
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
