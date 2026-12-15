#Requires AutoHotkey v2.0
; Live checks for the window switcher: row building (own windows
; present, desktop/shell windows absent, grouped by monitor) and
; show/close lifecycle of the overlay.
; Run with: AutoHotkey64.exe /ErrorStdOut tools\test-switcher.ahk
#Include test-globals.ahk
#Include ..\src\lib\win32.ahk
#Include ..\src\lib\grid.ahk
#Include ..\src\lib\agents.ahk
#Include ..\src\lib\switcher.ahk

; stubs for parts that live in other modules
Log(text) {
}
IsBrowserProc(proc) => false
IsSelfManagingProc(proc) => false
MarkPlaced(hwnd, mon, desired) {
}
SnapWindow(hwnd) {
}
ConfirmGroup() {
}

out := ""
Say(v) {
    global out
    out .= v "`n"
    try FileAppend(v "`n", A_Temp "\oh-switcher-trace.txt", "UTF-8")
}
fail := 0
Check(ok, label) {
    global fail
    if !ok
        fail++
    Say((ok ? "PASS " : "FAIL ") label)
}

guis := []
MakeWin(title, l, t) {
    global guis
    g := Gui(, title)
    g.Add("Text",, title)
    g.Show("x" l " y" t " w600 h400 NA")
    guis.Push(g)
    Sleep(200)
    return g.Hwnd
}

h1 := MakeWin("SwitcherProbe One", 100, 100)
h2 := MakeWin("SwitcherProbe Two", 800, 100)
Check(h1 && h2, "created probe windows")

rows := BuildSwitcherRows()
has1 := false, has2 := false, hasDesktop := false
prevMon := 0, grouped := true
for row in rows {
    if (row.hwnd = h1)
        has1 := true
    if (row.hwnd = h2)
        has2 := true
    cls := ""
    try cls := WinGetClass(row.hwnd)
    if (cls = "Progman" || cls = "WorkerW")
        hasDesktop := true
    if (row.mon < prevMon)
        grouped := false
    prevMon := row.mon
}
Check(has1 && has2, "probe windows appear in the switcher rows")
Check(!hasDesktop, "desktop/shell windows are excluded")
Check(grouped, "rows are grouped by monitor in ascending order")
Check(SwitcherInclude(h1), "a real window passes the switcher filter")
Check(!SwitcherInclude(DllCall("GetDesktopWindow", "ptr")), "the desktop window is filtered out")

ShowWindowSwitcher()
Sleep(400)
Check(gSwitcherGui != 0, "switcher overlay opens")
Check(gSwitcherLv && gSwitcherLv.GetCount() >= 2, "overlay lists the windows")
CloseSwitcher()
Sleep(150)
Check(gSwitcherGui = 0, "switcher overlay closes cleanly")

for g in guis
    try g.Destroy()
Say("failures=" fail)
FileAppend(out, A_Temp "\oh-test-switcher.txt")
ExitApp(fail ? 1 : 0)
