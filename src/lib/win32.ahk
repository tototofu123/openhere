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
