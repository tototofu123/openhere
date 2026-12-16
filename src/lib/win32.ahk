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
