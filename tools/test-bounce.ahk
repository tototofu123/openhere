#Requires AutoHotkey v2.0
; Standalone checks for the anti-bounce behaviour: a window is placed
; once, the re-assert holds are short and bounded, the deferred queue
; survives work queued while it is being drained, and the automatic
; tidy leaves the user's own windows alone.
; Run with: AutoHotkey64.exe /ErrorStdOut tools\test-bounce.ahk
#Include test-globals.ahk
#Include ..\src\lib\win32.ahk
#Include ..\src\lib\grid.ahk
#Include ..\src\lib\placement.ahk

; stubs for the parts that live in other modules
Log(text) {
}
TrackPlacement(hwnd, mon, desired) {
}
WinRestoreGuarded(hwnd) {
}
IsPopupDialog(hwnd) => false
IsAgentWindow(hwnd) => false
MonitorIndexFromHandle(hMon) => 1
AgentQuietApplies(proc) => true
QuietAgentWindow(hwnd, mon) {
}
LeastCrowdedMonitor() => 0
MaintainGroups() {
}
PollAgentCommands() {
}
RestoreWatch() {
}
RePlaceRestored(hwnd, mon) {
}
ActivateForTaskbar(hwnd, queuedAt := 0, expectPid := 0) {
}
gSelfManage := Map()
IsSelfManagingProc(proc) {
    global gSelfManage
    return gSelfManage.Has(StrLower(proc))
}
IsSpawnAppProc(proc) => false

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

; --- a window is placed exactly once -----------------------------
; A real window handle so the pid lookup works: the script's own GUI
; is not up, so use the desktop window of the explorer shell.
probe := DllCall("GetDesktopWindow", "ptr")
Check(probe != 0, "found a window to test with")
Check(!AlreadyPlaced(probe), "a window we never placed is not 'already placed'")
MarkPlaced(probe, 1, {l: 0, t: 0, r: 100, b: 100})
Check(AlreadyPlaced(probe), "a placed window is recognised")
Check(gPlaced[probe].mon = 1, "the placement remembers its monitor")
Check(gPlaced[probe].desired.r = 100, "the placement remembers its slot")

; a recycled handle pointing at a different app must not be trusted
gPlaced[probe] := {pid: 999999, mon: 1, desired: ""}
Check(!AlreadyPlaced(probe), "a recycled window handle is not trusted")
Check(!gPlaced.Has(probe), "a recycled window handle is dropped")

; --- the re-assert hold is short and bounded ---------------------
gPending := []
ScheduleReassert(4242, 7, 2, {l: 10, t: 20, r: 30, b: 40}, 3)
Check(gPending.Length = 1, "a hold is queued")
Check(gPending[1].delay = 1200, "the first check waits for the app's late restore")
Check(gPending[1].checks = 3, "the hold keeps three checks")
Check(gPending[1].attempt = 2, "the hold allows two corrections")

; a newer hold replaces the older one: a split window has a new shape
ScheduleReassert(4242, 7, 1, {l: 10, t: 20, r: 15, b: 40}, 2)
Check(gPending.Length = 1, "a newer hold replaces the old one instead of stacking")
Check(gPending[1].desired.r = 15, "the newer hold carries the new shape")
Check(gPending[1].checks = 2, "the newer hold carries its own check count")

; a second window gets its own hold
ScheduleReassert(4343, 7, 1, {l: 0, t: 0, r: 10, b: 10}, 2)
Check(gPending.Length = 2, "each window gets its own hold")

; --- the deferred queue survives work queued while draining ------
; The old watchdog rebuilt gPending AFTER it had run the due items, so
; a hold queued by that work was thrown away and the chain died after
; the first correction.
gPending := []
QueueDeferred(5555, "hotkeys", 0, 1, "", 0)
RegisterHotkeys(attempt) {
    global gPending
    QueueDeferred(6666, "hotkeys", 0, 2, "", 0)
}
Watchdog()
Check(gPending.Length = 1, "work queued while the queue drains survives")
Check(gPending[1].hwnd = 6666, "the queued work is the new one")

; --- the automatic tidy leaves the user's own windows alone ------
gPlaced := Map()
Check(!TidyMayMove(7777, true), "the automatic tidy skips windows we did not place")
MarkPlaced(7777, 1, "")
Check(TidyMayMove(7777, true), "the automatic tidy may move the windows we placed")
Check(TidyMayMove(8888, false), "the manual tidy still moves every window")

; --- an app that arranges itself is left alone -------------------
; Task Manager resizes its own window. Holding or tidying it means
; OpenHere and the app keep correcting each other — the "it keeps on
; tidying" complaint.
real := 0, realName := ""
active := WinExist("A")
for h in WinGetList() {
    if (h = active)
        continue
    if !DllCall("IsWindowVisible", "ptr", h, "int")
        continue
    if (WinGetMinMax(h) = 1)
        continue
    try name := WinGetProcessName(h)
    catch
        continue
    real := h
    realName := name
    break
}
Check(real != 0, "found a window to check")
if real {
    gSelfManage := Map()
    gSelfManage[StrLower(realName)] := true
    Check(!TidyMayMove(real, false), "the automatic tidy skips an app that arranges itself")
    gSelfManage := Map()
    if !GetKeyState("LButton", "P")
        Check(TidyMayMove(real, false), "other apps are still tidied")
}

; --- a maximized window stays maximized --------------------------
; The hold used to un-maximize the window and put it back into its
; cell: the user expands a window to full screen and it jumps back to
; half. A hold must never fight a maximize.
slot := {l: 100, t: 100, r: 600, b: 700}
Check(HoldBlockedReason(9999, slot, 1, false) = "maximized",
    "a maximized window is never pulled back into its cell")
Check(HoldBlockedReason(9999, slot, 0, false) = "",
    "a normal window in a cell is still corrected")
Check(HoldBlockedReason(9999, slot, 0, true) = "user is dragging",
    "a window under the user's hand is left alone")
Check(HoldBlockedReason(9999, "", 0, false) = "restored by the user",
    "a window the user restored is not maximized again")
Check(HoldBlockedReason(9999, "", 1, false) = "",
    "a window left maximized on its monitor is still held")
Check(HoldBlockedReason(9999, slot, -1, false) = "minimized",
    "a minimized window is not moved or burned a re-assert on")

; --- the user's own resize drops the hold ------------------------
; A window the user drags wider must keep that width. The hold is
; dropped, and the restore path remembers the shape the user gave it.
gPending := []
ScheduleReassert(4242, 7, 2, {l: 10, t: 20, r: 30, b: 40}, 3)
QueueDeferred(4343, "tidy", 7,,, 100)
ScheduleReassert(4444, 7, 1, {l: 0, t: 0, r: 10, b: 10}, 2)
Check(DropHold(4242), "a dropped hold is reported")
Check(gPending.Length = 2, "only the holds of that window are dropped")
Check(!DropHold(4242), "dropping a hold twice does nothing")
gMaxState := Map()
gMaxState[4242] := {mm: 0, full: false, mon: 7,
                     desired: {l: 10, t: 20, r: 30, b: 40}}
RememberShape(4242, {left: 10, top: 20, right: 900, bottom: 700})
Check(gMaxState[4242].desired.r = 900, "the shape the user gave the window is remembered")
Check(gMaxState[4242].desired.l = 10, "the remembered shape keeps its place")

; --- a birth-state window's seen-mark is released when retries exhaust --
; A tiny window is transient-rejected. While the retry chain runs, the
; seen-mark stays (the sweep must not spin). When the chain exhausts, the
; mark is released so the ~700ms sweep re-offers the window instead of it
; being skipped forever — a slow launcher cloaked >12s still gets placed
; once it becomes manageable.
tg := Gui()
tg.Add("Text",, "tiny")
tg.Show("x80 y80 w200 h100")
Sleep(250)
th := tg.Hwnd
Check(th != 0, "created a tiny test window")

; warmup gate: a window that existed at startup is left alone by the hook
gWarmupSeen := Map()
gSeen := Map()
gPlaced := Map()
tgPid := 0
DllCall("GetWindowThreadProcessId", "ptr", th, "uint*", &tgPid, "uint")
gWarmupSeen[th] := {pid: tgPid}
before := VisibleRect(th)
HandleWindow(th, false, true)
after := VisibleRect(th)
Check(before.left = after.left && before.top = after.top
    && before.right = after.right && before.bottom = after.bottom,
    "a pre-existing window is not moved when the hook reports it")
Check(!AlreadyPlaced(th), "a pre-existing window is not placed by the hook")
Check(!gSeen.Has(th), "the warmup gate runs before the window is even marked seen")

; a recycled handle (pid mismatch) drops the warmup verdict
gWarmupSeen[th] := {pid: 999999999}
HandleWindow(th, false, true)
Check(!gWarmupSeen.Has(th), "a recycled handle does not inherit the warmup verdict")

; transient chain: attempt 3 keeps the seen-mark and queues a retry ...
gSeen.Delete(th)
gPending := []
HandleWindow(th, false, false, 3)
Check(gSeen.Has(th), "the seen-mark stays while retries remain")
hasRetry := false
for item in gPending
    if (item.hwnd = th && item.kind = "retry")
        hasRetry := true
Check(hasRetry, "a birth-state window gets a retry queued")

; ... and exhaustion (attempt 4) releases it for the sweep
gSeen.Delete(th)
HandleWindow(th, false, false, 4)
Check(!gSeen.Has(th), "the seen-mark is released when the retry chain exhausts")
try tg.Destroy()

; --- user-shape attribution needs the cursor at the frame -------------
rcNear := {left: 100, top: 100, right: 400, bottom: 300}
Check(PointNearRect(250, 100, rcNear, 12), "cursor on the title strip is at the frame")
Check(PointNearRect(92, 200, rcNear, 12), "cursor on the invisible resize border is at the frame")
Check(!PointNearRect(50, 200, rcNear, 12), "cursor away from the window is not at its frame")

; --- an app that keeps its own geometry is remembered, not fought -----
ag := Gui()
ag.Add("Text",, "actual")
ag.Show("x300 y300 w500 h350")
Sleep(250)
ah := ag.Hwnd
gPlaced := Map()
MarkPlaced(ah, 1, {l: 0, t: 0, r: 100, b: 100})
AcceptActualGeometry(ah, 1)
arc := VisibleRect(ah)
Check(gPlaced.Has(ah) && gPlaced[ah].desired.r = arc.right && gPlaced[ah].desired.b = arc.bottom,
    "the shape the app actually kept replaces the slot we wanted")
try ag.Destroy()

; --- per-monitor placement presets -------------------------------------
gPlacement := "snap"
gMonitorModes := Map()
gMonitorModes[2] := "center"
gMonitorModes[3] := "never"
Check(MonitorPlacementMode(1) = "snap", "no preset falls back to the global placement")
Check(MonitorPlacementMode(2) = "center", "a monitor preset wins over the global placement")
Check(MonitorPlacementMode(3) = "never", "a never preset is honored")

Say("failures=" fail)
FileAppend(out, A_Temp "\oh-test-bounce.txt")
ExitApp(fail ? 1 : 0)
