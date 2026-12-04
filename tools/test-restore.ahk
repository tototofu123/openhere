#Requires AutoHotkey v2.0
; Regression for the dead-window prune path. RestoreWatch is copied from
; src\lib\restore.ahk — keep it in sync if that function changes.
gEnabled := true
gMaxState := Map()
gRestoreGuard := Map()
WindowCoversMonitor(hwnd, mon) => false
QueueDeferred(hwnd, kind, mon := 0, attempt := 0, desired := "", delay := 400) {
}

RestoreWatch() {
    global gMaxState, gRestoreGuard, gEnabled
    if (!gEnabled || gMaxState.Count = 0)
        return
    for hwnd, st in gMaxState.Clone() {
        if !DllCall("IsWindow", "ptr", hwnd) {
            ; gRestoreGuard only has entries for windows OpenHere itself
            ; restored, so deleting blindly throws on every other window.
            if gMaxState.Has(hwnd)
                gMaxState.Delete(hwnd)
            if gRestoreGuard.Has(hwnd)
                gRestoreGuard.Delete(hwnd)
            continue
        }
        mm := WinGetMinMax(hwnd)
        full := WindowCoversMonitor(hwnd, st.mon)
        restored := ((st.mm = 1 && mm = 0) || (st.full && !full && mm = 0))
        st.mm := mm
        st.full := full
        if !restored
            continue
        if (gRestoreGuard.Has(hwnd) && A_TickCount - gRestoreGuard[hwnd] < 2500)
            continue
        QueueDeferred(hwnd, "restore", st.mon, 0, "", 350)
    }
}


gMaxState[133512] := {mm: 0, full: false, mon: 0, desired: ""}
RestoreWatch()
ok := (gMaxState.Count = 0)
FileAppend((ok ? "PASS" : "FAIL") " dead window pruned without an error`n", A_Temp "\oh-test-restore.txt")
ExitApp(ok ? 0 : 1)
