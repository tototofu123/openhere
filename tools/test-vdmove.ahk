#Requires AutoHotkey v2.0
; Live checks for the internal virtual-desktop API: enumerate desktops,
; create one, move a window to it and back WITHOUT switching the
; visible desktop, then remove it. Run with:
; AutoHotkey64.exe /ErrorStdOut tools\test-vdmove.ahk
; NOTE: launches a real Notepad window on the current desktop for the
; duration of the test (~2 seconds), then closes it.
#Include test-globals.ahk
#Include ..\src\lib\win32.ahk

Log(text) {
}

out := ""
fail := 0
Say(s) {
    global out
    out .= s "`n"
}
Check(cond, msg) {
    global fail
    Say((cond ? "PASS " : "FAIL ") msg)
    if !cond
        fail++
}
ContainsGuid(list, guid) {
    for g in list
        if (g = guid)
            return true
    return false
}

Run("notepad.exe")
WinWait("ahk_class Notepad", , 5)
hwnd := WinExist("ahk_class Notepad")
Sleep(500)
Check(hwnd != 0, "probe Notepad opened")

home := WindowDesktopId(hwnd)
Check(home != "", "public API reports the Notepad's home desktop")

list0 := VDInternalList()
Check(list0.Length >= 1, "internal enumeration returns desktops (" list0.Length ")")
Check(ContainsGuid(list0, home), "internal list agrees with the public API on the home desktop")

cur := VDCurrentDesktopId()
Check(cur != "" && ContainsGuid(list0, cur), "current desktop resolves internally")

newId := VDCreateDesktop()
Check(newId != "" && newId != home, "created a new desktop without switching (" newId ")")
Check(VDCurrentDesktopId() = cur, "visible desktop unchanged after create")

ok := VDMovetoDesktop(hwnd, newId)
Sleep(600)
Check(ok, "move to the new desktop reports success")
Check(WindowDesktopId(hwnd) = newId, "Notepad now lives on the new desktop (public API)")
Check(WindowOnCurrentDesktop(hwnd) = 0, "Notepad is no longer on the visible desktop")
Check(VDCurrentDesktopId() = cur, "visible desktop still unchanged after the move (no hijack)")

okBack := VDMovetoDesktop(hwnd, home)
Sleep(600)
Check(okBack && WindowDesktopId(hwnd) = home, "moved back home")
Check(WindowOnCurrentDesktop(hwnd) = 1, "Notepad visible again")

removed := VDRemoveDesktop(newId, home)
Sleep(400)
Check(removed && !ContainsGuid(VDInternalList(), newId), "test desktop removed")

try WinClose(hwnd)
Say("failures=" fail)
FileAppend(out, A_Temp "\oh-test-vdmove.txt")
ExitApp(fail ? 1 : 0)
