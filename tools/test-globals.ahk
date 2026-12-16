; Shared globals/constants for standalone tests (mirrors the entry point).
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
gWarmupSeen := Map()    ; hwnd -> {pid} for windows that existed at startup
gTransientCycles := Map() ; hwnd -> birth-state retry cycles exhausted
gLastActive := Map()    ; hwnd -> tick of last time it was foreground
gSplitAt := Map()       ; hwnd -> tick when it was last split (avoid splitting twice)
gPlaceAt := Map()       ; hwnd -> tick of last placement (hook cooldown)
gPlaced := Map()        ; hwnd -> {pid, mon, desired} for windows we already placed
gMaxState := Map()      ; hwnd -> {mm, full, mon, desired} for windows we placed
gRestoreGuard := Map()  ; hwnd -> tick when OpenHere itself restored the window
gUserShape := Map()     ; hwnd -> last shape seen while the mouse button was down
gSelfManageProcs := Map()  ; proc -> true (apps that arrange themselves)
gSpawnProcs := Map()       ; proc -> true (apps that spawn from a running instance)
gBarVisibility := "always" ; group tab bar visibility (LoadConfig default)
gGroupStyle := "overlap"   ; group member display style (LoadConfig default)
gMediaProcs := Map()       ; media-player process names

; ---- agent-launched windows (issue #1)
gAgentQuiet := true
gAgentQuietProcs := Map()
gAgentProcs := []
gAgentCmdFile := ""
gRules := Map()         ; "notepad.exe" -> "cursor" | "never" | "monitor:N"
gEnabled := true
gPlacement := "center"
gMonitorModes := Map()
gRunAtStartup := true
gDebug := false
gLogPath := ""
gHookCallback := 0      ; keep referenced or the hook dies
gVDManager := 0
gVDChecked := false
gVDInternal := 0
gVDAppViews := 0
gVDInternalChecked := false
gEnumWindows := []
gPending := []          ; deferred re-checks / re-asserts (watchdog queue)

; ---- live drag tracking (issues #2 and #3)
gDragHwnd := 0
gDragRect := 0
gDragHist := []
gDragStartX := 0
gDragStartY := 0
gDragDwellMs := 400
gDragFastSpeed := 2500
gDragActive := false
gDragCell := 0
gDragMon := 0
gDragStartMon := 0
gDragOverlay := 0
gDragLastCellKey := ""
gDragSplitHwnd := 0
gDragSplitRect := 0

; ---- grouping (idea: like agent-bus rooms — a name, members, one speaker)
gGroups := []           ; live groups: {members, active, cell, gui, shown, offset, needRender}
gGroupMode := false     ; grouping mode on = click windows to select
gGroupEditGrp := 0      ; group being edited (0 = creating new)
gBarDragGrp := 0
gBarDragIdx := 0
gBarDragX := 0
gGroupNextHotkey := "^!Right"
gRaiseHotkey := "^!Up"
gLowerHotkey := "^!Down"
gSwitcherHotkey := "^!w"
gSwitcherGui := 0
gSwitcherLv := 0
gSwitcherRows := []
gGroupPrevHotkey := "^!Left"
gGroupSel := []         ; selection order
gGroupOverlays := Map() ; hwnd -> highlight gui
gGroupBanner := 0
gGroupHotkey := "^!g"
gEnabledHotkey := "^!o"
gActivateOnMove := true
gMediaProcs := Map()
gSnapHotkey := "^!s"
gTidyHotkey := "^!t"
gTaskbarHotkey := "^!b"
gGroupStyle := "overlap" 
gHookHandle := 0
