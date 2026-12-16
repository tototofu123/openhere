#Requires AutoHotkey v2.0
#SingleInstance Force

; ============================================================
;  OpenHere — apps open where you are
;  A free, portable, single-exe tray utility that moves every
;  newly opened window to the monitor your mouse cursor is on.
;  Idea 032 · https://github.com/tototofu123/openhere
; ============================================================
;  How it works, in one breath:
;  Windows tells us when a new top-level window shows up.
;  We check it is a real app window (not a cloaked ghost, not
;  the shell, not an owned dialog), look where your cursor is,
;  and quietly SetWindowPos it to that monitor's work area —
;  preserving maximized state and re-asserting briefly against
;  apps that restore their own saved geometry.
; ============================================================

; ---- Per-monitor DPI awareness: without this Windows lies
; ---- about coordinates on mixed-DPI monitor setups.
DllCall("SetThreadDpiAwarenessContext", "ptr", -4, "ptr")

; ---- constants
EVENT_OBJECT_SHOW   := 0x8002
WINEVENT_OUTOFCONTEXT := 0x0000
WINEVENT_SKIPOWNPROCESS := 0x0002
MONITOR_DEFAULTTONEAREST := 2
DWMWA_CLOAKED := 14
DWMWA_EXTENDED_FRAME_BOUNDS := 9
DWMWA_WINDOW_CORNER_PREFERENCE := 33
DWMWCP_DEFAULT := 0
DWMWCP_DONOTROUND := 1
GA_ROOT := 2
GW_OWNER := 4
GWL_EXSTYLE := -20
WS_CAPTION := 0x00C00000
WS_EX_TOOLWINDOW := 0x00000080
WS_EX_NOACTIVATE := 0x08000000
SWP_NOZORDER := 0x0004
SWP_NOSIZE := 0x0001
SWP_NOMOVE := 0x0002
SWP_FRAMECHANGED := 0x0020
SWP_NOACTIVATE := 0x0010
SWP_NOOWNERZORDER := 0x0200
SW_MAXIMIZE := 3

; ---- autostart lives in the per-user Run key, not a Startup .lnk:
; a .lnk pointing at a bare .ahk silently stops working if the AutoHotkey
; file association is ever changed or AHK is reinstalled somewhere else.
RUN_KEY := "HKCU\Software\Microsoft\Windows\CurrentVersion\Run"
RUN_NAME := "OpenHere"

; ---- crowded-viewport rules
MAX_WINDOWS := 9        ; beyond this, fall back to the overlapping mechanism
BROWSER_PROCS := ["chrome.exe", "msedge.exe", "firefox.exe", "opera.exe",
                  "brave.exe", "vivaldi.exe", "iron.exe", "chromium.exe"]

; ---- windows that ARE the shell (taskbar, start, search,
; ---- action center, IME). Never managed, never moved.
SHELL_CLASSES := [
    "Shell_TrayWnd", "Shell_SecondaryTrayWnd", "Progman", "WorkerW",
    "SysListView32", "TaskListThumbnailWnd", "NotifyIconOverflowWindow",
    "TopLevelWindowForOverflowXamlIsland", "XamlExplorerHostIslandWindow",
    "Windows.UI.Core.CoreWindow", "Windows.UI.Composition.DesktopWindowContentBridge"
]
SHELL_PROCESSES := [
    "searchhost.exe", "startmenuexperiencehost.exe", "shellexperiencehost.exe",
    "shellhost.exe", "applicationframehost.exe", "runtimebroker.exe",
    "textinputhost.exe", "widgets.exe", "msedgewebview2.exe"
]

; ---- state
gSeen := Map()          ; hwnd -> true (already handled)
gWarmupSeen := Map()    ; hwnd -> {pid} for windows that existed at startup (never auto-placed)
gTransientCycles := Map() ; hwnd -> birth-state retry cycles exhausted (seen-release cap)
gLastActive := Map()    ; hwnd -> tick of last time it was foreground
gSplitAt := Map()       ; hwnd -> tick when it was last split (avoid splitting twice)
gPlaceAt := Map()       ; hwnd -> tick of last placement (hook cooldown)
gPlaced := Map()        ; hwnd -> {pid, mon, desired} for windows we already placed
gMaxState := Map()      ; hwnd -> {mm, full, mon, desired} for windows we placed
gRestoreGuard := Map()  ; hwnd -> tick when OpenHere itself restored the window
gUserShape := Map()     ; hwnd -> last shape seen while the mouse button was down

; ---- agent-launched windows (issue #1)
gAgentQuiet := true
gAgentQuietProcs := Map()   ; per-process quiet overrides from agent commands
gAgentProcs := []
gAgentCmdFile := ""
gRules := Map()         ; "notepad.exe" -> "cursor" | "never" | "monitor:N"
gEnabled := true
gPlacement := "center"
gMonitorModes := Map()  ; monitor index -> snap|center|never ([monitors] presets)
gRunAtStartup := true
gDebug := false
gLogPath := ""
gHookCallback := 0      ; keep referenced or the hook dies
gVDManager := 0         ; IVirtualDesktopManager COM ptr (0 = unavailable)
gVDChecked := false     ; virtual-desktop COM creation attempted
gVDInternal := 0        ; IVirtualDesktopManagerInternal COM ptr (0 = unavailable)
gVDAppViews := 0        ; IApplicationViewCollection COM ptr
gVDInternalChecked := false
gEnumWindows := []      ; scratch buffer for Win32AllWindows enumeration
gDestroyCallback := 0   ; same for the destroy hook
gPending := []          ; deferred re-checks / re-asserts (watchdog queue)

; ---- live drag tracking (issues #2 and #3)
gDragHwnd := 0
gDragRect := 0
gDragHist := []         ; recent cursor samples during a drag {x, y, t}
gDragStartX := 0
gDragStartY := 0
gDragDwellMs := 400     ; ms stopped mid-drag before the target goes fine (1/6)
gDragFastSpeed := 2500  ; px/s flick toward an edge that signals the fine half
gDragActive := false
gDragCell := 0
gDragMon := 0
gDragStartMon := 0
gDragOverlay := 0
gDragLastCellKey := ""
gDragSplitHwnd := 0       ; occupant to halve when dropping on a taken cell
gDragSplitRect := 0       ; the half that occupant keeps

; ---- grouping (idea: like agent-bus rooms — a name, members, one speaker)
gGroups := []           ; live groups: {members, active, cell, gui, shown, offset, needRender}
gGroupMode := false     ; grouping mode on = click windows to select
gGroupEditGrp := 0      ; group being edited in group mode (0 = creating a new group)
gBarDragGrp := 0        ; group whose tab is being drag-reordered
gBarDragIdx := 0
gBarDragX := 0
gGroupSel := []         ; selection order
gGroupOverlays := Map() ; hwnd -> highlight gui
gGroupBanner := 0
gGroupHotkey := "^!g"
gGroupNextHotkey := "^!Right"
gGroupPrevHotkey := "^!Left"
gRaiseHotkey := "^!Up"
gLowerHotkey := "^!Down"
gSwitcherHotkey := "^!w"
gSwitcherGui := 0
gSwitcherLv := 0
gSwitcherRows := []
gEnabledHotkey := "^!o"
gActivateOnMove := true
gMediaProcs := Map()
gSnapHotkey := "^!s"
gTidyHotkey := "^!t"
gTaskbarHotkey := "^!b"
gGroupStyle := "overlap" 
gHookHandle := 0


#Include lib\config.ahk
#Include lib\win32.ahk
#Include lib\grid.ahk
#Include lib\agents.ahk
#Include lib\placement.ahk
#Include lib\restore.ahk
#Include lib\drag.ahk
#Include lib\tray.ahk
#Include lib\groups.ahk
#Include lib\taskbar.ahk
#Include lib\switcher.ahk

; ------------------------------------------------------------
; Start
; ------------------------------------------------------------
LoadConfig()
try ApplyRunAtStartup()   ; self-heal the Run key (path/AHK may have moved)
catch Error as err
    Log("autostart registration failed: " err.Message)
BuildTray()
CoordMode "Mouse", "Screen"   ; v2 defaults to Client-relative — placement needs screen coords
Persistent()   ; v2: tray-only scripts exit when startup ends unless marked persistent
SetTimer(Watchdog, 400)   ; drains the deferred re-check / re-assert queue + group upkeep
SetTimer(DragWatch, 60)   ; track live drags, suspend placement, snap on drop
SetTimer(WatchUserShape, 60)   ; a window the user is resizing is theirs, not ours
WarmupSeen()   ; never treat the windows you already had as "new" on launch
RestoreGroups()   ; groups saved by a previous run (matched by pid+title)
SetTimer(SweepNewWindows, 700)   ; hook fallback: catch windows the hook missed
RegisterHotkeys()
OnExit(GroupCleanupExit)   ; restore minimized group members on quit
OnMessage(0x201, BarMouseDown)   ; tab drag-reorder tracking
OnMessage(0x202, BarMouseUp)
; Tray left-click toggle lives in BuildTray (ClickCount=1 + Default item).
; Do NOT also register OnMessage(0x404): the menu fires on WM_LBUTTONDOWN
; and an OnMessage UP handler would toggle a second time per click.
try WriteToggleHelper()
catch Error as err
    Log("toggle helper failed: " err.Message)
try EnsureDesktopShortcut()
catch Error as err
    Log("desktop shortcut failed: " err.Message)
gHookCallback := CallbackCreate(OnWinShow)
gHookHandle := DllCall("SetWinEventHook",
    "uint", EVENT_OBJECT_SHOW, "uint", EVENT_OBJECT_SHOW,
    "ptr", 0, "ptr", gHookCallback,
    "uint", 0, "uint", 0,
    "uint", WINEVENT_OUTOFCONTEXT | WINEVENT_SKIPOWNPROCESS, "ptr")
if !gHookHandle
    Log("SetWinEventHook FAILED — falling back is required (this should not happen)")
gDestroyCallback := CallbackCreate(OnWinDestroy)
gDestroyHandle := DllCall("SetWinEventHook",
    "uint", 0x8001, "uint", 0x8001,   ; EVENT_OBJECT_DESTROY
    "ptr", 0, "ptr", gDestroyCallback,
    "uint", 0, "uint", 0,
    "uint", WINEVENT_OUTOFCONTEXT | WINEVENT_SKIPOWNPROCESS, "ptr")
if !gDestroyHandle
    Log("destroy hook FAILED — recycled handles rely on pid checks alone")
Log("OpenHere running; hook=" Hex(gHookHandle) " ini=" ConfigPath())
Log("main screen=" Hex(PrimaryMonitor()) " (the one with the primary taskbar)")

; ============================================================
;  Grouping — press the group hotkey, click the windows you want
;  (translucent highlight, click again to unselect), press the
;  hotkey again to confirm. Members stack into one cell with a
;  floating tab bar: click a tab to switch, arrows when there are
;  more tabs than fit, bar visible only while a member is active.
;  Vocabulary borrowed from agent-bus: a group is a room; the
;  active member is the speaker.
; ============================================================

#HotIf gGroupMode
; No ~ prefix: selection clicks are swallowed in group mode so they
; never reach the window being clicked (no accidental link clicks).
LButton::GroupModeClick()
Esc::GroupEsc()
#HotIf
